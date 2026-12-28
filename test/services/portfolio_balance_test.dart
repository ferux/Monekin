import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/details/utils/transaction_details.utils.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/account/security_service.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/extensions/date.extensions.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/date-utils/date_period.dart';
import 'package:monekin/core/models/date-utils/date_period_state.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/ui_number_formatter.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';

import '../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  final instant = DateTime.utc(2026, 12, 1, 9);
  final opening = instant.subtract(const Duration(hours: 1));
  late final db = AppDB.instance;
  late final accounts = AccountService.instance;
  late final holdings = HoldingService.instance;
  late final currencies = CurrencyService.instance;

  Future<Account> open(
    String id, {
    String code = 'USD',
    double initial = 0,
    DateTime? opened,
    AccountTrackingMode tracking = AccountTrackingMode.holdings,
  }) async {
    await accounts.insertAccount(
      AccountInDB(
        id: id,
        name: id,
        type: AccountType.investment,
        trackingMode: tracking,
        date: opened ?? opening,
        iniValue: initial,
        isSaving: false,
        iconId: 'wallet',
        displayOrder: 0,
        currencyId: code,
      ),
    );
    return (await accounts.getAccountById(id).first)!;
  }

  Future<void> checkBalances(
    Account account,
    DateTime date,
    double expected,
  ) async {
    expect(
      await accounts.getAccountMoney(account: account, date: date).first,
      expected,
    );
    expect(
      await accounts
          .getAccountsMoney(
            accountIds: [account.id],
            date: date,
            convertToPreferredCurrency: false,
          )
          .first,
      expected,
    );
  }

  Future<Account> switchMode(
    Account account,
    AccountTrackingMode mode,
    DateTime date,
  ) async {
    await db.transaction(() async {
      await holdings.convertTrackingMode(
        accountId: account.id,
        to: mode,
        date: date,
        snapshotCash: await accounts
            .getAccountCash(account: account, date: date)
            .first,
      );
      await accounts.updateAccount(account.copyWith(trackingMode: mode));
    });
    return (await accounts.getAccountById(account.id).first)!;
  }

  for (final withPositions in [false, true]) {
    test(
      'switching tracking mode carries snapshot cash once (positions: $withPositions)',
      () async {
        final id = 'cash-$withPositions';
        final date = DateTime(2020, 1, 2);
        var account = await open(id, code: 'EUR', opened: DateTime(2020));
        await SecurityService.instance.insertSecurity(
          SecurityInDB(
            id: id,
            name: id,
            type: SecurityType.stock,
            currencyId: 'EUR',
            currentPrice: 50,
          ),
        );
        await holdings.saveAccountSnapshot(
          accountId: id,
          date: date,
          cash: 120,
          positions: [
            if (withPositions) (securityId: id, quantity: 3, avgCostPrice: 42),
          ],
        );
        final income =
            (await CategoryService.instance.getMainCategories().first)
                .firstWhere((c) => c.type.isIncome);
        for (final (day, value) in [(1, 5.0), (3, 10.0)]) {
          await TransactionService.instance.insertTransaction(
            TransactionInDB(
              id: '$id-$day',
              accountID: id,
              date: DateTime(2020, 1, day, 12),
              categoryID: income.id,
              type: TransactionType.income,
              value: value,
              isHidden: false,
            ),
          );
        }

        final switchDate = DateTime(2020, 1, 4);
        final expected = withPositions ? 280.0 : 130.0;
        await checkBalances(account, switchDate, expected);
        account = await switchMode(
          account,
          AccountTrackingMode.transactions,
          switchDate,
        );
        expect(account.iniValue, 0);
        expect(
          await accounts
              .getAccountCash(account: account, date: switchDate)
              .first,
          130,
        );
        await checkBalances(account, switchDate, expected);
        await checkBalances(account, DateTime(2020, 1, 1, 23), 5);
        if (withPositions) {
          final position = (await holdings.getHolding(id, id).first)!;
          expect(position.quantity, 3);
          expect(position.avgCostPrice, 42);
        }

        account = await switchMode(
          account,
          AccountTrackingMode.holdings,
          DateTime(2020, 1, 5),
        );
        account = await switchMode(
          account,
          AccountTrackingMode.transactions,
          DateTime(2020, 1, 6),
        );
        await checkBalances(account, DateTime(2020, 1, 6), expected);
        expect(
          await accounts
              .getAccountCash(account: account, date: switchDate)
              .first,
          130,
        );
        await checkBalances(account, switchDate, expected);
        final rows = await (db.select(
          db.transactions,
        )..where((t) => t.accountID.equals(id))).get();
        expect(
          rows.where((t) => t.type.isIncomeOrExpense).map((t) => t.value),
          unorderedEquals([5, 10]),
        );
        expect(
          rows.where((t) => t.type.isInvestment).map((t) => t.value),
          withPositions ? [0] : [],
        );

        await holdings.buy(
          accountId: id,
          securityId: id,
          quantity: 1,
          pricePerUnit: 50,
          date: DateTime(2020, 1, 7),
        );
        await checkBalances(account, DateTime(2020, 1, 7), expected);
        account = await switchMode(
          account,
          AccountTrackingMode.holdings,
          DateTime(2020, 1, 8),
        );
        account = await switchMode(
          account,
          AccountTrackingMode.transactions,
          DateTime(2020, 1, 9),
        );
        await checkBalances(account, DateTime(2020, 1, 9), expected);
        expect(
          await accounts
              .getAccountCash(account: account, date: DateTime(2020, 1, 9))
              .first,
          80,
        );

        final anchor = (await holdings.getAccountSnapshots(id).first)[1];
        await holdings.deleteAccountSnapshot(anchor.id, id);
        expect(
          await db
              .customSelect(
                'SELECT key FROM ferux_settings WHERE key = ?',
                variables: [
                  Variable.withString('snapshotCashAnchor:${anchor.id}'),
                ],
              )
              .get(),
          isEmpty,
        );
        await accounts.deleteAccount(id);
      },
    );
  }

  test('failed mode switch leaves the cash anchor and the opening trade uncommitted', () async {
    final account = await open('rollback', code: 'EUR', opened: DateTime(2020));
    await SecurityService.instance.insertSecurity(
      const SecurityInDB(
        id: 'rollback-stock',
        name: 'Stock',
        type: SecurityType.stock,
        currencyId: 'EUR',
        currentPrice: 50,
      ),
    );
    await holdings.saveAccountSnapshot(
      accountId: account.id,
      date: DateTime(2020, 1, 2),
      cash: 120,
      positions: [
        (securityId: 'rollback-stock', quantity: 3, avgCostPrice: 42),
      ],
    );
    final original =
        (await holdings.getAccountSnapshots(account.id).first).single;
    await db.customStatement('''
      CREATE TRIGGER reject_conversion BEFORE UPDATE ON accounts
      WHEN NEW.id = 'rollback'
      BEGIN SELECT RAISE(ABORT, 'rejected'); END
    ''');
    final date = DateTime(2020, 1, 3);
    await expectLater(
      switchMode(account, AccountTrackingMode.transactions, date),
      throwsA(isA<Exception>()),
    );
    expect(
      (await accounts.getAccountById(account.id).first)!.trackingMode,
      AccountTrackingMode.holdings,
    );
    expect(
      await (db.select(
        db.transactions,
      )..where((t) => t.accountID.equals(account.id))).get(),
      isEmpty,
    );
    expect(
      await db
          .customSelect(
            'SELECT key FROM ferux_settings WHERE key = ?',
            variables: [
              Variable.withString('snapshotCashAnchor:${original.id}'),
            ],
          )
          .get(),
      isEmpty,
    );
    await checkBalances(account, date, 270);
    await db.customStatement('DROP TRIGGER reject_conversion');
    await switchMode(account, AccountTrackingMode.transactions, date);
    await accounts.deleteAccount(account.id);
    expect(
      await db
          .customSelect(
            'SELECT key FROM ferux_settings WHERE key = ?',
            variables: [
              Variable.withString('snapshotCashAnchor:${original.id}'),
            ],
          )
          .get(),
      isEmpty,
    );
  });

  test(
    'Accept today cannot credit an uncovered sale after switching to snapshots',
    () async {
      final account = await open(
        'settlement',
        initial: 100,
        tracking: AccountTrackingMode.transactions,
      );
      final transactions = TransactionService.instance;
      await SecurityService.instance.insertSecurity(
        const SecurityInDB(
          id: 'settlement-stock',
          name: 'Stock',
          type: SecurityType.stock,
          currencyId: 'USD',
          currentPrice: 10,
        ),
      );
      final now = DateTime.now();
      for (final (id, date, qty, status) in [
        ('purchased', now.subtract(const Duration(hours: 2)), 2.0, null),
        (
          'scheduled',
          now.add(const Duration(days: 1)),
          -2.0,
          TransactionStatus.pending,
        ),
        ('sold', now.subtract(const Duration(hours: 1)), -2.0, null),
      ]) {
        await transactions.insertTransaction(
          TransactionInDB(
            id: id,
            date: date,
            type: TransactionType.investment,
            accountID: account.id,
            securityID: 'settlement-stock',
            quantity: qty,
            pricePerUnit: 10,
            value: -qty * 10,
            status: status,
            isHidden: false,
          ),
        );
      }

      await holdings.convertTrackingMode(
        accountId: account.id,
        to: AccountTrackingMode.holdings,
        date: now,
        snapshotCash: 100,
      );
      await accounts.updateAccount(
        account.copyWith(trackingMode: AccountTrackingMode.holdings),
      );
      final switched = (await accounts.getAccountById(account.id).first)!;
      final pending = (await transactions
          .getTransactionById('scheduled')
          .first)!;
      await expectLater(
        transactions.updateTransaction(
          buildAcceptedTransaction(pending, datetime: DateTime.now()),
        ),
        throwsA(isA<SnapshotTradePostingException>()),
      );

      expect(
        (await transactions.getTransactionById('scheduled').first)!.status,
        TransactionStatus.pending,
      );
      await checkBalances(switched, DateTime.now(), 100);
      expect(await holdings.getHoldingsForAccount(account.id).first, isEmpty);

      await transactions.updateTransaction(
        pending.copyWith(
          date: DateTime.now(),
          status: const Value(TransactionStatus.voided),
        ),
      );
      await expectLater(
        transactions.updateStatus(pending.id, TransactionStatus.reconciled),
        throwsA(isA<SnapshotTradePostingException>()),
      );
      expect(
        (await transactions.getTransactionById(pending.id).first)!.status,
        TransactionStatus.voided,
      );
      await holdings.convertTrackingMode(
        accountId: account.id,
        to: AccountTrackingMode.transactions,
      );
      await accounts.updateAccount(account);
      await checkBalances(account, DateTime.now(), 100);
    },
  );

  for (final soldInSnapshot in [false, true]) {
    test(
      'a covered sale cannot post in Holdings (sold in snapshot: $soldInSnapshot)',
      () async {
        final id = 'covered-$soldInSnapshot';
        final account = await open(
          id,
          initial: 100,
          tracking: AccountTrackingMode.transactions,
        );
        final transactions = TransactionService.instance;
        await SecurityService.instance.insertSecurity(
          SecurityInDB(
            id: id,
            name: id,
            type: SecurityType.stock,
            currencyId: 'USD',
            currentPrice: 10,
          ),
        );
        final now = DateTime.now();
        await holdings.buy(
          accountId: id,
          securityId: id,
          quantity: 2,
          pricePerUnit: 10,
          date: now.subtract(const Duration(hours: 2)),
        );
        await transactions.insertTransaction(
          TransactionInDB(
            id: id,
            date: now.add(const Duration(days: 1)),
            accountID: id,
            securityID: id,
            quantity: -2,
            pricePerUnit: 10,
            value: 20,
            type: TransactionType.investment,
            isHidden: false,
            status: TransactionStatus.pending,
          ),
        );
        // Load before switching modes to exercise a stale editor as well.
        final pending = (await transactions.getTransactionById(id).first)!;
        await holdings.convertTrackingMode(
          accountId: id,
          to: AccountTrackingMode.holdings,
          date: now.subtract(const Duration(hours: 1)),
          snapshotCash: 80,
        );
        await accounts.updateAccount(
          account.copyWith(trackingMode: AccountTrackingMode.holdings),
        );
        if (soldInSnapshot) {
          await holdings.saveAccountSnapshot(
            accountId: id,
            date: now.subtract(const Duration(minutes: 1)),
            cash: 100,
            positions: [],
          );
        }
        final switched = (await accounts.getAccountById(id).first)!;
        await checkBalances(switched, now, 100);
        final accepted = buildAcceptedTransaction(pending, datetime: now);
        await expectLater(
          transactions.updateTransaction(accepted),
          throwsA(isA<SnapshotTradePostingException>()),
        );
        expect(
          (await transactions.getTransactionById(id).first)!.status,
          TransactionStatus.pending,
        );
        expect(
          (await holdings.getHolding(id, id).first)?.quantity ?? 0,
          soldInSnapshot ? 0 : 2,
        );
        await checkBalances(switched, now, 100);

        await holdings.convertTrackingMode(
          accountId: id,
          to: AccountTrackingMode.transactions,
        );
        await accounts.updateAccount(account);
        await checkBalances(account, now, 100);
        expect((await holdings.getHolding(id, id).first)!.quantity, 2);
        expect(await transactions.updateTransaction(accepted), 1);
        expect(await holdings.getHolding(id, id).first, isNull);
        await checkBalances(account, now, 100);
      },
    );
  }

  test('balance charts stay at local midnight through both clock changes', () {
    for (final start in [DateTime(2026, 3, 7), DateTime(2026, 10, 31)]) {
      final end = DateTime(start.year, start.month, start.day + 3);
      expect(start.balanceDatesUntil(end), [
        for (var i = 0; i <= 3; i++)
          DateTime(start.year, start.month, start.day + i),
      ]);
    }
  });

  test('closing balances use one calendar day for cash, snapshots and both transfer legs', () async {
    final from = await open('fx-debit', code: 'GBP', initial: 100);
    final to = await open('fx-credit', code: 'CAD', initial: 10);
    final cutoff = DateTime(2027, 2).balanceBeforeBoundary;
    for (final (code, rate) in [('GBP', 1.5), ('CAD', 0.5)]) {
      for (final offset in [0, 1]) {
        await db
            .into(db.exchangeRates)
            .insert(
              ExchangeRateInDB(
                id: 'fx-$code-$offset',
                currencyCode: code,
                date: DateTime(2027, 1, 31 + offset),
                exchangeRate: rate + offset,
              ),
            );
      }
    }
    await holdings.saveAccountSnapshot(
      accountId: to.id,
      date: DateTime(2027, 1, 30),
      cash: 20,
      positions: [],
    );
    await TransactionService.instance.insertTransaction(
      TransactionInDB(
        id: 'fx-transfer',
        type: TransactionType.transfer,
        accountID: from.id,
        receivingAccountID: to.id,
        date: DateTime(2027, 1, 31, 12),
        value: 100,
        valueInDestiny: 300,
        isHidden: false,
      ),
    );

    for (final (account, expected) in [(from, 0), (to, 160)]) {
      expect(
        await accounts
            .getAccountMoney(
              account: account,
              date: cutoff,
              convertToPreferredCurrency: true,
            )
            .first,
        expected,
      );
      expect(
        await accounts
            .getAccountsMoney(accountIds: [account.id], date: cutoff)
            .first,
        expected,
      );
    }
    expect(
      await accounts
          .getAccountsMoney(
            accountIds: [from.id, to.id],
            date: DateTime(2027, 2),
          )
          .first,
      480,
    );
  });

  test(
    'single and aggregate balances compare instants across UTC offsets',
    () async {
      await open('travel', initial: 100);
      await db.customStatement(
        "UPDATE accounts SET date = '2026-12-01T14:00:00.000 +06:00' WHERE id = 'travel'",
      );
      db.markTablesUpdated([db.accounts]);
      await holdings.saveAccountSnapshot(
        accountId: 'travel',
        date: instant,
        cash: 120,
        positions: [],
      );
      final account = (await accounts.getAccountById('travel').first)!;
      await checkBalances(account, opening, 100);
      await checkBalances(
        account,
        instant.add(const Duration(minutes: 30)),
        120,
      );
    },
  );

  test(
    'period balances match the half-open ledger at both midnights',
    () async {
      final account = await open('monthly', initial: 100);
      final income = (await CategoryService.instance.getMainCategories().first)
          .firstWhere((c) => c.type.isIncome);
      final period = DatePeriodState(
        datePeriod: DatePeriod.customRange(DateTime(2027), DateTime(2027, 2)),
      );
      for (final (date, amount) in [
        (period.startDate!, 20.0),
        (period.endDate!, 30.0),
      ]) {
        await TransactionService.instance.insertTransaction(
          TransactionInDB(
            id: 'monthly-$amount',
            accountID: account.id,
            type: TransactionType.income,
            date: date,
            value: amount,
            categoryID: income.id,
            isHidden: false,
          ),
        );
      }

      await checkBalances(account, period.openingBalanceDate!, 100);
      await checkBalances(account, period.closingBalanceDate!, 120);
      await checkBalances(account, period.endDate!, 150);
      final change = await accounts
          .getAccountsBalanceRelativeChange(
            accounts: [account],
            startDate: period.startDate,
            endDate: period.endDate,
            convertToPreferredCurrency: false,
          )
          .first;
      expect(change, closeTo(0.2, 1e-8));
    },
  );

  test(
    'cash and positions follow trade instants across offsets in both replays',
    () async {
      final account = await open(
        'trades',
        initial: 100,
        tracking: AccountTrackingMode.transactions,
      );
      await SecurityService.instance.insertSecurity(
        const SecurityInDB(
          id: 'stock',
          name: 'Stock',
          type: SecurityType.stock,
          currencyId: 'USD',
          currentPrice: 10,
        ),
      );
      // The local time of the sale sorts before the purchase.
      await db.customStatement("""
      INSERT INTO transactions(id, accountID, date, type, value, securityID, quantity, pricePerUnit)
      VALUES ('buy', 'trades', '2026-12-01T15:00:00.000 +06:00', 'N', -50, 'stock', 5, 10),
             ('sell', 'trades', '2026-12-01T12:30:00.000 +03:00', 'N', 20, 'stock', -2, 10)
    """);
      db.markTablesUpdated([db.transactions]);

      expect(
        await accounts.getAccountCash(account: account, date: instant).first,
        50,
      );
      await checkBalances(account, instant, 100);
      final afterSale = instant.add(const Duration(minutes: 30));
      await checkBalances(account, afterSale, 100);
      final values = await holdings.getHoldingValuationsAtDate(afterSale, [
        account.id,
      ]).first;
      expect(values.single.market, 30);
      await holdings.recomputeHolding(
        accountId: account.id,
        securityId: 'stock',
      );
      expect(
        (await holdings.getHolding(account.id, 'stock').first)!.quantity,
        3,
      );
    },
  );

  test(
    'a rejected currency rename leaves the account and its rates intact',
    () async {
      final local = Currency(
        code: 'LCL',
        name: 'Local',
        symbol: 'L',
        isDefault: false,
      );
      await currencies.insertCurrency(local);
      final account = await open('locked-code', code: local.code);
      await holdings.saveAccountSnapshot(
        accountId: account.id,
        date: instant,
        cash: 10,
        positions: [],
      );
      final rate = ExchangeRateInDB(
        id: 'local-rate',
        currencyCode: local.code,
        date: opening,
        exchangeRate: 1.0,
      );
      await db.into(db.exchangeRates).insert(rate);

      expect(
        await currencies.saveCurrencyAndRates(
          code: local.code,
          currency: local.copyWith(code: 'ALT'),
          removedIds: [rate.id],
          rates: [],
        ),
        isFalse,
      );
      expect(
        (await accounts.getAccountById(account.id).first)!.currencyId,
        local.code,
      );
      expect(
        (await db.select(db.exchangeRates).get()).map((r) => r.id),
        contains(rate.id),
      );
      expect(
        await currencies.updateCurrency(
          local.code,
          local.copyWith(decimalPlaces: 0),
        ),
        0,
      );
      expect(
        await currencies.updateCurrency(
          local.code,
          local.copyWith(symbol: 'Ł'),
        ),
        1,
      );
    },
  );

  test('an unused custom currency can be renamed with a new rate', () async {
    final custom = Currency(
      code: 'LOC',
      name: 'Local',
      symbol: 'L',
      isDefault: false,
    );
    await currencies.insertCurrency(custom);
    final rate = ExchangeRateInDB(
      id: 'rename-rate',
      currencyCode: custom.code,
      date: opening,
      exchangeRate: 1.5,
    );

    expect(
      await currencies.saveCurrencyAndRates(
        code: custom.code,
        currency: custom.copyWith(code: 'ALT'),
        removedIds: [],
        rates: [rate],
      ),
      isTrue,
    );
    final saved = await (db.select(
      db.exchangeRates,
    )..where((row) => row.id.equals(rate.id))).getSingle();
    expect(saved.currencyCode, 'ALT');
  });

  test('snapshot cash includes the boundary posting once and date filters remain half-open', () async {
    final account = await open('boundary');
    final income = (await CategoryService.instance.getMainCategories().first)
        .firstWhere((c) => c.type.isIncome);
    for (final (id, seconds) in [('same', 0), ('later', 1)]) {
      await TransactionService.instance.insertTransaction(
        TransactionInDB(
          id: id,
          date: instant.add(Duration(seconds: seconds)),
          type: TransactionType.income,
          accountID: account.id,
          value: 20,
          isHidden: false,
          categoryID: income.id,
        ),
      );
    }
    await holdings.saveAccountSnapshot(
      accountId: account.id,
      date: instant,
      cash: 100,
      positions: [],
    );
    await checkBalances(account, instant, 100);
    await checkBalances(account, instant.add(const Duration(seconds: 1)), 120);
    final range = TransactionFilterSet(
      accountsIDs: [account.id],
      maxDate: instant,
    );
    expect(
      await TransactionService.instance.getTransactions(filters: range).first,
      isEmpty,
    );
  });

  test('a transfer at the cutoff counts on both accounts without shifting the snapshot', () async {
    final from = await open('outgoing', initial: 100);
    final to = await open('incoming');
    await TransactionService.instance.insertTransaction(
      TransactionInDB(
        id: 'fx',
        accountID: from.id,
        receivingAccountID: to.id,
        date: instant,
        type: TransactionType.transfer,
        value: 30,
        valueInDestiny: 29,
        isHidden: false,
      ),
    );
    await holdings.saveAccountSnapshot(
      accountId: from.id,
      date: instant,
      cash: 70,
      positions: [],
    );
    await checkBalances(from, instant, 70);
    await checkBalances(to, instant, 29);
    expect(
      await accounts
          .getAccountsMoney(
            accountIds: [from.id, to.id],
            date: instant,
            convertToPreferredCurrency: false,
          )
          .first,
      99,
    );
  });

  test('currency is locked for cash-only snapshots and unlocked after the last removal', () async {
    final account = await open('locked');
    final changed = account.copyWith(currencyId: 'EUR');
    await holdings.saveAccountSnapshot(
      accountId: account.id,
      date: instant,
      cash: 10,
      positions: [],
    );
    expect(await accounts.hasSnapshots(account.id).getSingle(), isTrue);
    await expectLater(
      accounts.updateAccount(changed),
      throwsA(isA<SnapshotCurrencyLocked>()),
    );
    expect(
      (await accounts.getAccountById(account.id).first)!.currencyId,
      'USD',
    );
    final snapshot = await holdings
        .getEffectiveSnapshot(account.id, instant)
        .first;
    await holdings.deleteAccountSnapshot(snapshot!.id, account.id);
    expect(await accounts.updateAccount(changed), isTrue);
  });

  test('a custom currency cannot cascade through a security, and old BTC values keep six decimals', () async {
    await UserSettingService.instance.setItem(
      SettingKey.preferredCurrency,
      'USD',
    );
    final btc = Currency(
      code: 'BTC',
      name: 'Bitcoin',
      symbol: '₿',
      decimalPlaces: 6,
    );
    await db.into(db.currencies).insertOnConflictUpdate(btc);
    await db
        .into(db.exchangeRates)
        .insert(
          ExchangeRateInDB(
            id: 'btc-rate',
            currencyCode: 'BTC',
            date: DateTime(2026, 11),
            exchangeRate: 10000,
          ),
        );
    final local = Currency(
      code: 'LOC',
      name: 'Local',
      symbol: 'L',
      isDefault: false,
    );
    await currencies.insertCurrency(local);
    final account = await open('btc-broker', code: 'BTC');
    final securities = SecurityService.instance;
    const security = SecurityInDB(
      id: 'ABC',
      name: 'ABC',
      ticker: 'ABC',
      type: SecurityType.stock,
      currencyId: 'USD',
    );
    await securities.insertSecurity(security);
    await holdings.saveAccountSnapshot(
      accountId: account.id,
      date: opening,
      cash: 0,
      positions: [(securityId: 'ABC', quantity: 1, avgCostPrice: 8)],
    );
    Future<MarketQuote> quote(String ticker) async =>
        MarketQuote(symbol: ticker, currencyCode: 'USD', price: 10);
    await holdings.refreshPortfolio(
      account.id,
      clock: () => instant,
      fetchQuote: quote,
    );

    // Reproduce a legacy file whose account was edited before currency locking.
    await db.update(db.accounts).replace(account.copyWith(currencyId: 'USD'));
    expect(
      await currencies.updateCurrency('BTC', btc.copyWith(decimalPlaces: 2)),
      0,
    );
    final changed = (await accounts.getAccountById(account.id).first)!;
    await expectLater(
      holdings.refreshPortfolio(
        account.id,
        clock: () => instant.add(const Duration(minutes: 1)),
        fetchQuote: quote,
      ),
      throwsA(isA<SnapshotCurrencyMismatch>()),
    );

    await securities.updateSecurity(security.copyWith(currencyId: 'LOC'));
    expect(await currencies.deleteCurrency('LOC'), 0);
    final snapshot =
        (await holdings.getAccountSnapshots(account.id).first).first;
    expect(snapshot.savedValue, closeTo(0.001, 1e-8));
    final currency = snapshot.displayCurrency(changed.currency);
    expect(currency.code, 'BTC');
    expect(currency.decimalPlaces, 6);
    expect(
      UINumberFormatter.currency(
        amountToConvert: snapshot.savedValue!,
        currency: currency,
      ).getFormattedAmount(),
      contains('0.001'),
    );

    await securities.updateSecurity(security);
    expect(await currencies.deleteCurrency('LOC'), 1);
  });
}
