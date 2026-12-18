import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';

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
