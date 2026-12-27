import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/account/security_service.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/currency/currency.dart';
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
  }) async {
    await accounts.insertAccount(
      AccountInDB(
        id: id,
        name: id,
        type: AccountType.investment,
        trackingMode: AccountTrackingMode.holdings,
        date: opening,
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
