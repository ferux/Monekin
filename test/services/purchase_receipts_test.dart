import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction_exchange.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/helpers/transaction_write_error.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  late AppDB db;
  late TransactionService service;

  final euro = Currency(code: 'EUR', name: 'Euro', symbol: '€');
  final ruble = Currency(code: 'RUB', name: 'Ruble', symbol: '₽');

  TransactionInDB expense({double charge = 2000}) {
    return TransactionInDB(
      id: 'expense',
      date: DateTime(2026, 12, 19),
      accountID: 'account',
      categoryID: 'groceries',
      value: -charge,
      type: TransactionType.expense,
      isHidden: false,
    );
  }

  PurchaseReceipt receipt({bool estimated = true, Currency? currency}) {
    return PurchaseReceipt(
      amount: 20,
      currency: currency ?? euro,
      estimatedCharge: estimated,
    );
  }

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    service = TransactionService.forTesting(db);

    await db.into(db.currencies).insert(euro);
    await db.into(db.currencies).insert(ruble);
    await db
        .into(db.accounts)
        .insert(
          AccountInDB(
            id: 'account',
            name: 'Spending',
            iniValue: 0,
            date: DateTime(2020),
            type: AccountType.money,
            isSaving: false,
            trackingMode: AccountTrackingMode.transactions,
            iconId: 'wallet',
            displayOrder: 0,
            currencyId: 'RUB',
          ),
        );

    await db
        .into(db.categories)
        .insert(
          const CategoryInDB(
            id: 'groceries',
            name: 'Groceries',
            iconId: 'wallet',
            color: '#4385be',
            type: CategoryType.E,
            displayOrder: 0,
          ),
        );

    for (final tag in ['shopping', 'vacation']) {
      await db
          .into(db.tags)
          .insert(
            TagInDB(id: tag, name: tag, color: '#4385be', displayOrder: 0),
          );
    }
  });

  tearDown(() => db.close());

  test(
    'removing tags from a stale selection keeps the entire selection unchanged',
    () async {
      final tags = TagService.forTesting(db);
      for (final id in ['first', 'second']) {
        await service.saveTransactionWithDetails(
          expense().copyWith(id: id),
          isEdit: false,
          tagIds: ['shopping'],
        );
      }
      await service.deleteTransaction('second');

      await expectLater(
        tags.replaceTransactionTags({'first': [], 'second': []}),
        throwsA(
          isA<MissingTransactionException>().having(
            (error) => transactionWriteError(t, error).title,
            'message',
            t.transaction.list.transaction_missing,
          ),
        ),
      );
      final first = (await service.getTransactionById('first').first)!;
      expect(first.tags.single.id, 'shopping');

      await tags.replaceTransactionTags({'first': []});
      expect((await service.getTransactionById('first').first)!.tags, isEmpty);
    },
  );

  test('unknown write errors never expose SQL, amounts or notes', () {
    final feedback = transactionWriteError(
      t,
      StateError(
        'UPDATE transactions SET value = 756.43, notes = private-note-example',
      ),
    );
    expect(feedback.title, t.transaction.list.write_failed);
    expect(feedback.message, isNull);
  });

  for (final type in [TransactionType.transfer, TransactionType.investment]) {
    test(
      'a category edit involving $type rolls back the full selection',
      () async {
        final original = expense();
        await service.insertTransaction(original);
        if (type.isTransfer) {
          final wallet = await db.select(db.accounts).getSingle();
          await db
              .into(db.accounts)
              .insert(
                wallet.copyWith(id: 'eur', name: 'Euro', currencyId: 'EUR'),
              );
        } else {
          await db
              .into(db.securities)
              .insert(
                const SecurityInDB(
                  id: 'security',
                  name: 'Security',
                  type: SecurityType.stock,
                  currencyId: 'RUB',
                ),
              );
        }
        final other = TransactionInDB(
          id: 'other',
          accountID: original.accountID,
          date: original.date,
          isHidden: false,
          type: type,
          value: 10,
          receivingAccountID: type.isTransfer ? 'eur' : null,
          securityID: type.isInvestment ? 'security' : null,
        );
        await service.insertTransaction(other);
        await expectLater(
          service.updateTransactions([
            original.copyWith(notes: const Value('changed')),
            other.copyWith(categoryID: Value(original.categoryID)),
          ]),
          throwsA(
            isA<InvalidTransactionCategoryException>().having(
              (error) => transactionWriteError(t, error).title,
              'feedback',
              t.transaction.list.category_unavailable,
            ),
          ),
        );
        final saved = await db.select(db.transactions).get();
        expect(saved, unorderedEquals([original, other]));
      },
    );
  }

  test('an exchange needs two valid amounts in different currencies', () {
    for (final amount in [null, 0.0, -1.0, double.infinity, double.nan]) {
      expect(
        TransactionExchange.between(
          source: euro,
          sent: 100,
          destination: ruble,
          received: amount,
        ),
        isNull,
      );
    }
    expect(
      TransactionExchange.between(
        source: euro,
        sent: 0,
        destination: ruble,
        received: 10,
      ),
      isNull,
    );
    expect(
      TransactionExchange.between(
        source: euro,
        sent: 100,
        destination: euro,
        received: 90,
      ),
      isNull,
    );
  });

  test('link changes refresh the parent without editing its debit', () async {
    await service.insertTransaction(expense());
    await service.insertTransaction(expense(charge: 50).copyWith(id: 'extra'));
    final stream = StreamIterator(
      service
          .getTransactionById('expense')
          .asyncMap(
            (tx) async => (await service.rowsWithLinks([tx!])).single.group,
          ),
    );
    addTearDown(stream.cancel);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current, isNull);

    await service.linkTransactions('expense', ['extra']);
    expect(await stream.moveNext().timeout(const Duration(seconds: 3)), isTrue);
    expect(stream.current!.totals.values.single, -2050);
    await service.deleteTransaction('extra');
    expect(await stream.moveNext().timeout(const Duration(seconds: 3)), isTrue);
    expect(stream.current, isNull);
  });

  test('mixed currency groups use dated rates and preserve separate amounts when missing', () async {
    final account = (await db.select(db.accounts).get()).single;
    await db
        .into(db.accounts)
        .insert(account.copyWith(id: 'eur', name: 'Euro', currencyId: 'EUR'));
    await db
        .into(db.userSettings)
        .insert(
          const UserSetting(
            settingKey: SettingKey.preferredCurrency,
            settingValue: 'RUB',
          ),
        );
    await service.insertTransaction(expense());
    await service.insertTransaction(
      expense(charge: 5).copyWith(id: 'extra', accountID: 'eur'),
    );
    await service.linkTransactions('expense', ['extra']);

    final tx = (await service.getTransactionById('expense').first)!;
    final initial = (await service.rowsWithLinks([tx])).single.group!;
    expect(initial.totals.values, unorderedEquals([-2000, -5]));
    for (final (day, rate) in [(18, 100.0), (20, 120.0)]) {
      await db
          .into(db.exchangeRates)
          .insert(
            ExchangeRateInDB(
              id: 'eur-$day',
              currencyCode: 'EUR',
              date: DateTime(2026, 12, day),
              exchangeRate: rate,
            ),
          );
    }

    final converted = (await service.rowsWithLinks([tx])).single.group!;
    expect(converted.totals.values.single, -2500);
    expect(converted.estimated, isTrue);
  });

  test('effective rate uses the confirmed debit per unit of receipt', () async {
    await service.saveTransactionWithDetails(
      expense(charge: 22),
      isEdit: false,
      tagIds: [],
      purchaseReceipt: receipt(estimated: false),
    );
    final tx = (await service.getTransactionById('expense').first)!;
    expect(tx.exchange!.quote(ExchangeRateDirection.direct), (
      base: 'EUR',
      rate: 1.1,
      quote: 'RUB',
    ));
    expect(tx.exchange!.quote(ExchangeRateDirection.indirect), (
      base: 'RUB',
      rate: 20 / 22,
      quote: 'EUR',
    ));
    tx.purchaseReceipt = receipt();
    expect(tx.exchange, isNull);
  });

  test(
    'a linked posting on either side cannot become a recurring template',
    () async {
      final parent = expense();
      final child = expense().copyWith(id: 'child');
      await service.insertTransaction(parent);
      await service.insertTransaction(child);
      await service.linkTransactions(parent.id, [child.id]);
      for (final tx in [parent, child]) {
        await expectLater(
          service.saveTransactionWithDetails(
            tx.copyWith(
              intervalPeriod: const Value(Periodicity.month),
              intervalEach: const Value(1),
            ),
            isEdit: true,
            tagIds: [],
          ),
          throwsA(isA<LinkedRecurrenceException>()),
        );
        expect(
          (await service.getTransactionById(tx.id).first)!
              .recurrentInfo
              .isNoRecurrent,
          isTrue,
        );
      }
      await service.unlinkTransaction(parent.id, child.id);
      await service.updateTransaction(
        child.copyWith(
          intervalPeriod: const Value(Periodicity.month),
          intervalEach: const Value(1),
        ),
      );
      expect(
        (await service.getTransactionById(child.id).first)!
            .recurrentInfo
            .isRecurrent,
        isTrue,
      );
    },
  );

  test(
    'savings accounts allow transfers but cannot fund linked expenses',
    () async {
      final wallet = (await db.select(db.accounts).get()).single;
      await db
          .into(db.accounts)
          .insert(wallet.copyWith(id: 'save', name: 'Savings', isSaving: true));
      await service.saveTransactionWithDetails(
        TransactionInDB(
          id: 'moving',
          accountID: 'save',
          receivingAccountID: 'account',
          type: TransactionType.transfer,
          date: DateTime(2026, 12, 1),
          value: 20,
          isHidden: false,
        ),
        isEdit: false,
        tagIds: [],
      );
      await expectLater(
        service.saveTransactionWithDetails(
          expense(charge: 5).copyWith(accountID: 'save'),
          isEdit: false,
          tagIds: [],
          parentId: 'moving',
        ),
        throwsA(isA<SavingsAccountException>()),
      );
      expect((await service.getTransactions().first).single.id, 'moving');
    },
  );

  test('a deleted selection aborts all edits with a typed error', () async {
    final saved = expense();
    await service.insertTransaction(saved);
    await expectLater(
      service.updateTransactions([
        saved.copyWith(status: const Value(TransactionStatus.voided)),
        saved.copyWith(id: 'missing'),
      ]),
      throwsA(isA<MissingTransactionException>()),
    );
    expect(
      (await service.getTransactionById(saved.id).first)!.status,
      saved.status,
    );
  });

  test(
    'a rejected bulk approval keeps every selected payment pending',
    () async {
      final wallet = (await db.select(db.accounts).get()).single;
      await db
          .into(db.accounts)
          .insert(wallet.copyWith(id: 'other', name: 'Other'));
      final rows = [
        for (final id in ['other', wallet.id])
          expense(charge: 7).copyWith(
            id: id,
            accountID: id,
            status: const Value(TransactionStatus.pending),
          ),
      ];
      for (final row in rows) {
        await service.insertTransaction(row);
      }
      await db.update(db.accounts).replace(wallet.copyWith(isSaving: true));

      await expectLater(
        service.updateTransactions(
          rows.map(
            (row) =>
                row.copyWith(status: const Value(TransactionStatus.reconciled)),
          ),
        ),
        throwsA(isA<SavingsAccountException>()),
      );

      final saved = await db.select(db.transactions).get();
      expect(saved.map((row) => row.status), [
        TransactionStatus.pending,
        TransactionStatus.pending,
      ]);
    },
  );

  test(
    'accepting or swiping a pending expense rechecks the savings flag',
    () async {
      final wallet = (await db.select(db.accounts).get()).single;
      await db
          .into(db.accounts)
          .insert(wallet.copyWith(id: 'other', name: 'Other'));
      await service.insertTransaction(
        expense(charge: 50).copyWith(id: 'parent', accountID: 'other'),
      );
      final pending = expense(charge: 7)
          .copyWith(status: const Value(TransactionStatus.pending));
      await service.saveTransactionWithDetails(
        pending,
        isEdit: false,
        tagIds: [],
        parentId: 'parent',
      );
      await db.update(db.accounts).replace(wallet.copyWith(isSaving: true));

      await expectLater(
        service.updateTransaction(pending.copyWith(status: const Value(null))),
        throwsA(isA<SavingsAccountException>()),
      );
      await expectLater(
        service.updateStatus(pending.id, TransactionStatus.reconciled),
        throwsA(isA<SavingsAccountException>()),
      );
      expect(
        (await service.getTransactionById(pending.id).first)!.status,
        TransactionStatus.pending,
      );
      expect(
        await service.updateStatus(pending.id, TransactionStatus.voided),
        1,
      );
      await expectLater(
        service.updateStatus(pending.id, null),
        throwsA(isA<SavingsAccountException>()),
      );
      await service.unlinkTransaction('parent', pending.id);
      final candidates = await service.linkCandidates('parent', '', 20).first;
      expect(candidates, isEmpty);
      await expectLater(
        service.linkTransactions('parent', [pending.id]),
        throwsStateError,
      );
    },
  );

  test('groups preserve debits, filters, dates and the cash ledger', () async {
    final dinner = expense(charge: 50);
    await service.insertTransaction(dinner);
    await service.saveTransactionWithDetails(
      dinner.copyWith(id: 'tips', value: -5),
      isEdit: false,
      tagIds: [],
      parentId: dinner.id,
    );
    await service.insertTransaction(
      dinner.copyWith(
        id: 'taxi',
        value: -3,
        date: dinner.date.add(const Duration(days: 1)),
      ),
    );
    await service.linkTransactions(dinner.id, ['taxi']);

    final page = await service.getTransactions().first;
    final rows = await service.rowsWithLinks(page);
    expect(rows.length, 2);
    final main = rows.singleWhere((r) => r.transaction.id == dinner.id);
    expect(main.transaction.value, -50);
    expect(main.group!.totals.values.single, -58);
    expect(main.group!.days, 2);
    expect(main.group!.nestedIds, {'tips'});
    expect(rows.first.parent?.id, dinner.id);
    final tips = page.singleWhere((t) => t.id == 'tips');
    expect((await service.rowsWithLinks([tips])).single.parent?.id, dinner.id);
    expect(
      (await service.rowsWithLinks([main.transaction]))
          .single
          .group!
          .totals
          .values
          .single,
      -58,
    );
    expect(
      await service
          .getTransactionsValueBalance(convertToPreferredCurrency: false)
          .first,
      -58,
    );

    await service.unlinkTransaction(dinner.id, 'taxi');
    final updated = await service.rowsWithLinks(page);
    expect(
      updated.singleWhere((r) => r.group != null).group!.totals.values.single,
      -55,
    );
    await service.deleteTransaction(dinner.id);
    final remaining = await service.rowsWithLinks(
      await service.getTransactions().first,
    );
    expect(remaining.map((row) => row.transaction.id), ['taxi', 'tips']);
    expect(remaining.last.parent, isNull);
  });

  test(
    'depth, conflicting parents and lost parent roll back the whole request',
    () async {
      for (final id in ['a', 'b', 'c', 'd']) {
        await service.insertTransaction(expense().copyWith(id: id));
      }
      await service.linkTransactions('a', ['b']);
      await expectLater(
        service.linkTransactions('b', ['c']),
        throwsA(anything),
      );
      await expectLater(
        service.linkTransactions('c', ['a']),
        throwsA(anything),
      );
      await expectLater(
        service.linkTransactions('c', ['d', 'b']),
        throwsA(anything),
      );
      expect(
        (await service.linkCandidates('a', '', 20).first)
            .map((tx) => tx.id)
            .toSet(),
        {'c', 'd'},
      );
      await expectLater(
        service.saveTransactionWithDetails(
          expense(),
          isEdit: false,
          tagIds: ['shopping'],
          parentId: 'missing',
        ),
        throwsStateError,
      );
      expect(await service.getTransactionById('expense').first, isNull);
    },
  );

  test('list and detail show the stored purchase and account charge', () async {
    await service.saveTransactionWithDetails(
      expense(),
      isEdit: false,
      tagIds: ['vacation', 'vacation'],
      purchaseReceipt: receipt(),
    );

    final listItem = (await service.getTransactions().first).single;
    expect(listItem.value, -2000);
    expect(listItem.tags.map((tag) => tag.id), ['vacation']);
    expect(listItem.purchaseReceipt?.amount, 20);
    expect(listItem.purchaseReceipt?.currency.code, 'EUR');
    expect(listItem.purchaseReceipt?.estimatedCharge, isTrue);

    final stream = StreamIterator(service.getTransactionById('expense'));
    addTearDown(stream.cancel);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current?.purchaseReceipt?.estimatedCharge, isTrue);

    await service.saveTransactionWithDetails(
      expense(),
      isEdit: true,
      tagIds: ['vacation'],
      purchaseReceipt: receipt(estimated: false),
    );

    expect(await stream.moveNext(), isTrue);
    expect(stream.current?.purchaseReceipt?.estimatedCharge, isFalse);

    await service.saveTransactionWithDetails(
      expense(charge: 2035),
      isEdit: true,
      tagIds: ['shopping', 'vacation'],
      purchaseReceipt: receipt(estimated: false),
    );

    final edited = await service.getTransactionById('expense').first;
    expect(edited?.value, -2035);
    expect(edited?.purchaseReceipt?.amount, 20);
    expect(
      edited?.tags.map((tag) => tag.id),
      unorderedEquals(['shopping', 'vacation']),
    );

    await service.saveTransactionWithDetails(
      expense(charge: 2035),
      isEdit: true,
      tagIds: ['vacation'],
    );

    final ordinary = await service.getTransactionById('expense').first;
    expect(ordinary?.value, -2035);
    expect(ordinary?.purchaseReceipt, isNull);
  });

  test('a receipt write failure rolls back the charge and tags', () async {
    await service.saveTransactionWithDetails(
      expense(),
      isEdit: false,
      tagIds: ['vacation'],
      purchaseReceipt: receipt(),
    );

    await db.customStatement('''
      CREATE TRIGGER reject_receipt_update BEFORE UPDATE ON ferux_transactions
      BEGIN SELECT RAISE(ABORT, 'receipt write failure'); END
    ''');

    await expectLater(
      service.saveTransactionWithDetails(
        expense(charge: 2035),
        isEdit: true,
        tagIds: ['shopping'],
        purchaseReceipt: receipt(estimated: false),
      ),
      throwsA(isA<SqliteException>()),
    );

    final saved = await service.getTransactionById('expense').first;
    expect(saved?.value, -2000);
    expect(saved?.tags.map((tag) => tag.id), ['vacation']);
    expect(saved?.purchaseReceipt?.estimatedCharge, isTrue);
  });

  test('deleting an expense removes its stored purchase receipt', () async {
    await service.saveTransactionWithDetails(
      expense(),
      isEdit: false,
      tagIds: [],
      purchaseReceipt: receipt(),
    );

    expect(await service.deleteTransaction('expense'), 1);
    expect(await service.getTransactionById('expense').first, isNull);
    expect(
      await db
          .customSelect('SELECT transaction_id FROM ferux_transactions')
          .get(),
      isEmpty,
    );
  });

  test(
    'editing distinguishes a saved estimate from a manually entered charge',
    () async {
      await service.saveTransactionWithDetails(
        expense(),
        isEdit: false,
        tagIds: [],
        purchaseReceipt: receipt(),
      );
      final controller = TransactionFormController(
        transactionToEdit: await service.getTransactionById('expense').first,
      )..initialize();
      addTearDown(controller.dispose);

      expect(controller.transactionValue, 2000);
      expect(controller.purchaseAmount, 20);
      expect(controller.isPurchaseChargeEstimated, isTrue);

      controller.amountTextController.selection = const TextSelection.collapsed(
        offset: 2,
      );
      expect(controller.isPurchaseChargeEstimated, isTrue);

      controller.amountTextController.text = '2035';
      expect(controller.transactionValue, 2035);
      expect(controller.isPurchaseChargeEstimated, isFalse);

      final originalAccount = await db.select(db.accounts).getSingle();
      controller.setFromAccount(
        Account.fromDB(originalAccount.copyWith(currencyId: 'EUR'), euro),
      );
      expect(controller.showsPurchaseReceipt, isFalse);
      expect(controller.transactionValue, 20);
      expect(controller.amountTextController.text, '20');
    },
  );

  test(
    'foreign receipts require a positive charge and different currency',
    () async {
      for (final charge in [0.0, -1.0, double.infinity, double.nan]) {
        await expectLater(
          service.saveTransactionWithDetails(
            expense(charge: charge),
            isEdit: false,
            tagIds: [],
            purchaseReceipt: receipt(),
          ),
          throwsArgumentError,
        );
      }

      await expectLater(
        service.saveTransactionWithDetails(
          expense(),
          isEdit: false,
          tagIds: [],
          purchaseReceipt: receipt(currency: ruble),
        ),
        throwsArgumentError,
      );
      expect(await service.getTransactions().first, isEmpty);
    },
  );
}
