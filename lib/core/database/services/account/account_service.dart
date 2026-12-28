import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/account/snapshot_cash.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/utils/converters/date_converters.dart';
import 'package:monekin/core/extensions/date.extensions.dart';
import 'package:monekin/core/extensions/numbers.extensions.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:rxdart/rxdart.dart';

enum AccountDataFilter { income, expense, balance }

class SnapshotCurrencyLocked implements Exception {
  const SnapshotCurrencyLocked();
}

class AccountService {
  static final _cardEndingPattern = RegExp(r'^[0-9]{4}$');

  final AppDB db;

  AccountService._(this.db);
  static final AccountService instance = AccountService._(AppDB.instance);

  @visibleForTesting
  AccountService.forTesting(this.db);

  Future<int> insertAccount(AccountInDB account) {
    return db.transaction(() async {
      await _validateAccountName(account);

      final rowId = await db.into(db.accounts).insert(account);
      if (account is Account) await _saveAccountExtension(account);

      return rowId;
    });
  }

  Selectable<bool> hasSnapshots(String accountId) => db
      .customSelect(
        'SELECT EXISTS(SELECT 1 FROM accountSnapshots WHERE accountID = ?) AS hasSnapshots',
        variables: [Variable.withString(accountId)],
        readsFrom: {db.accountSnapshots},
      )
      .map((row) => row.read<bool>('hasSnapshots'));

  Future<bool> updateAccount(AccountInDB account) {
    return db.transaction(() async {
      final currentAccount = await (db.select(
        db.accounts,
      )..where((row) => row.id.equals(account.id))).getSingleOrNull();

      if (currentAccount == null) return false;

      if (currentAccount.currencyId != account.currencyId &&
          await hasSnapshots(account.id).getSingle()) {
        throw const SnapshotCurrencyLocked();
      }

      if (currentAccount.name != account.name ||
          currentAccount.groupName != account.groupName) {
        await _validateAccountName(account);
      }

      final updated = await db.update(db.accounts).replace(account);
      if (!updated) return false;

      if (account is Account) {
        await _saveAccountExtension(account);
      } else if (currentAccount.type != account.type) {
        await _deleteCardAliases(account.id);
        await db.customUpdate(
          '''
          UPDATE ferux_accounts SET is_card = 0, card_last_four = NULL
          WHERE account_id = ?
          ''',
          variables: [Variable.withString(account.id)],
          updates: {db.accounts},
        );
      }

      return true;
    });
  }

  Future<void> _validateAccountName(AccountInDB account) async {
    final existingAccounts = await db.select(db.accounts).get();
    if (existingAccounts.any((other) => other.conflictsWithName(account))) {
      throw const AccountNameConflict();
    }
  }

  Future<void> _saveAccountExtension(Account account) async {
    final isCard = account.formType == AccountFormType.card;
    if (isCard) _validateCardEndings(account);

    await _deleteCardAliases(account.id);
    if (!isCard && account.includeInAvailable) {
      await db.customUpdate(
        'DELETE FROM ferux_accounts WHERE account_id = ?',
        variables: [Variable.withString(account.id)],
        updates: {db.accounts},
      );
      return;
    }

    await db.customUpdate(
      '''
      INSERT INTO ferux_accounts (
        account_id, is_card, card_last_four, include_in_available
      ) VALUES (?, ?, ?, ?)
      ON CONFLICT(account_id) DO UPDATE SET
        is_card = excluded.is_card,
        card_last_four = excluded.card_last_four,
        include_in_available = excluded.include_in_available
      ''',
      variables: [
        Variable.withString(account.id),
        Variable.withInt(isCard ? 1 : 0),
        Variable<String>(isCard ? account.cardLastFour : null),
        Variable.withInt(account.includeInAvailable ? 1 : 0),
      ],
      updates: {db.accounts},
    );

    if (isCard && account.cardAliases.isNotEmpty) {
      await db.batch((batch) {
        for (final (position, ending) in account.cardAliases.indexed) {
          batch.customStatement(
            '''
            INSERT INTO ferux_card_aliases (account_id, position, card_last_four)
            VALUES (?, ?, ?)
            ''',
            [account.id, position, ending],
          );
        }
      });
    }
  }

  void _validateCardEndings(Account account) {
    final endings = <String>{};
    for (final ending in [?account.cardLastFour, ...account.cardAliases]) {
      if (ending.length != 4 || !_cardEndingPattern.hasMatch(ending)) {
        throw const FormatException(
          'Card endings must contain four ASCII digits.',
        );
      }
      if (!endings.add(ending)) {
        throw const FormatException(
          'Card endings must be unique within an account.',
        );
      }
    }
  }

  Future<void> _deleteCardAliases(String accountId) async {
    await db.customUpdate(
      'DELETE FROM ferux_card_aliases WHERE account_id = ?',
      variables: [Variable.withString(accountId)],
      updates: {db.accounts},
    );
  }

  Future<int> deleteAccount(String accountId) {
    return db.transaction(() async {
      final deleted = await (db.delete(
        db.accounts,
      )..where((row) => row.id.equals(accountId))).go();

      await deleteOrphanedFeruxData(db);

      return deleted;
    });
  }

  Stream<List<Account>> getAccounts({
    Expression<bool> Function(Accounts acc, Currencies curr)? predicate,
    OrderBy Function(Accounts acc, Currencies curr)? orderBy,
    int? limit,
    int? offset,
  }) {
    return db
        .getAccountsWithFullData(
          predicate: predicate,
          orderBy:
              orderBy ??
              (acc, curr) => OrderBy([OrderingTerm.asc(acc.displayOrder)]),
          limit: (a, currency) => Limit(limit ?? -1, offset),
        )
        .watch()
        .asyncMap(_loadAccountExtensions);
  }

  Future<List<Account>> _loadAccountExtensions(List<Account> accounts) async {
    if (accounts.isEmpty) return accounts;

    final rows = await db.customSelect('''
      SELECT
        options.account_id, options.is_card, options.card_last_four,
        options.include_in_available, aliases.card_last_four AS alias_ending
      FROM ferux_accounts AS options
      LEFT JOIN ferux_card_aliases AS aliases ON aliases.account_id = options.account_id
      ORDER BY options.account_id, aliases.position
    ''').get();
    final extensionByAccountId = groupBy(
      rows,
      (row) => row.read<String>('account_id'),
    );

    return [
      for (final account in accounts)
        if (extensionByAccountId[account.id] case final savedOptions?)
          Account.fromDB(
            account,
            account.currency,
            isCard: savedOptions.first.read<int>('is_card') == 1,
            cardLastFour: savedOptions.first.readNullable<String>(
              'card_last_four',
            ),
            cardAliases: [
              for (final option in savedOptions)
                ?option.readNullable<String>('alias_ending'),
            ],
            includeInAvailable:
                savedOptions.first.read<int>('include_in_available') == 1,
          )
        else
          account,
    ];
  }

  Stream<List<String>> watchAvailableAccountIds() {
    return db
        .customSelect(
          '''
          SELECT accounts.id
          FROM accounts
          LEFT JOIN ferux_accounts ON ferux_accounts.account_id = accounts.id
          WHERE accounts.type = ?
            AND COALESCE(ferux_accounts.include_in_available, 1) = 1
          ORDER BY accounts.id
          ''',
          variables: [Variable.withString(AccountType.money.name)],
          readsFrom: {db.accounts},
        )
        .map((row) => row.read<String>('id'))
        .watch();
  }

  Stream<Account?> getAccountById(String id) {
    return getAccounts(
      predicate: (a, c) => a.id.equals(id),
      limit: 1,
    ).map((res) => res.firstOrNull);
  }

  // --- Crud end --- //

  // ---------------------------------------------------------------------------
  // Accounts metrics & balances
  // ---------------------------------------------------------------------------

  String _joinAccountAndRate(
    DateTime? date, {
    String columnName = 'excRate',
    String accountTableName = 'accounts',
  }) =>
      '''
    LEFT JOIN
      (
          SELECT currencyCode,
                  exchangeRate
            FROM exchangeRates er
            WHERE date = (
                            SELECT MAX(date) 
                              FROM exchangeRates
                              WHERE currencyCode = er.currencyCode 
                              ${date != null ? 'AND  date <= ?' : ''}
                        )
            ORDER BY currencyCode
      )
      AS $columnName ON $accountTableName.currencyId = $columnName.currencyCode
    ''';

  DateTime _endOfToday() =>
      DateTime.now().justDay(dayOffset: 1).balanceBeforeBoundary;

  /// The **cash** side of an account at [date] (defaults to now): its opening
  /// balance plus its ledger, with portfolio snapshots taking over from the
  /// ledger where they exist (see [_getSnapshotCashAdjustment]).
  ///
  /// This is [getAccountMoney] without the market value of the account's
  /// holdings. Use it to know how much spendable money an account holds, and to
  /// prefill the cash of a new portfolio snapshot.
  ///
  /// By default the returned amount is in the account currency.
  Stream<double> getAccountCash({
    required Account account,
    DateTime? date,
    TransactionFilterSet trFilters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = false,
  }) {
    date ??= _endOfToday();

    final statusFiltered = trFilters.copyWith(
      status: TransactionStatus.getStatusThatCountsForStats(trFilters.status),
    );
    final baseFilter = statusFiltered.copyWith(
      accountsIDs: [account.id],
      maxDate: date,
    );

    final iniStream = account.date.isAfter(date)
        ? Stream.value(0.0)
        : Stream.value(account.iniValue).switchMap((ini) {
            if (!convertToPreferredCurrency) return Stream.value(ini);
            return ExchangeRateService.instance
                .calculateExchangeRateToPreferredCurrency(
                  amount: ini,
                  fromCurrency: account.currency.code,
                  date: date,
                );
          });

    final ledgerTx = TransactionService.instance.getTransactionsValueBalance(
      filters: baseFilter,
      includeMaxDate: true,
      convertToPreferredCurrency: convertToPreferredCurrency,
      exchDate: date,
    );

    final snapshotAnchor = _getSnapshotCashAdjustment(
      accountIds: [account.id],
      date: date,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );

    return Rx.combineLatest3(
      iniStream,
      ledgerTx,
      snapshotAnchor,
      (double ini, double ledger, double anchor) => ini + ledger + anchor,
    );
  }

  /// Get the amount of money that an account has in a certain period of time,
  /// specified in the [date] param. If the [date] param is null, it will return
  /// the money of the account right now.
  ///
  /// The balance is the account's cash ([getAccountCash]) plus the market value
  /// of the securities it holds.
  ///
  /// You can add filters for the transactions that will be taken into account to calculate
  /// this balance, via the [trFilters] param.
  ///
  /// By default, the returned amount will be in the account currency.
  ///
  /// Example:
  ///
  /// ```dart
  /// final account = Account(/*....*/)
  ///
  /// final moneyStream = getAccountMoney(
  ///   account: account,
  ///   date: DateTime.now(),
  ///   convertToPreferredCurrency: true,
  /// );
  ///
  /// moneyStream.listen((money) {
  ///   Logger.printDebug('Money: \$\${money.toStringAsFixed(2)}');
  /// });
  /// ```
  Stream<double> getAccountMoney({
    required Account account,
    DateTime? date,
    TransactionFilterSet trFilters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = false,
  }) {
    date ??= _endOfToday();

    final cash = getAccountCash(
      account: account,
      date: date,
      trFilters: trFilters,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );

    final holdings = HoldingService.instance.getHoldingsMarketValue(
      accountIds: [account.id],
      convertToPreferred: convertToPreferredCurrency,
      convertToCurrency: convertToPreferredCurrency
          ? null
          : account.currency.code,
      date: date,
    );

    return Rx.combineLatest2(
      cash,
      holdings,
      (double c, double h) =>
          (c + h).roundWithDecimals(account.currency.decimalPlaces),
    );
  }

  /// Correction that lets portfolio snapshots own the **cash** of the accounts
  /// tracked in [AccountTrackingMode.holdings], or explicitly carried into
  /// [AccountTrackingMode.transactions] during conversion.
  ///
  /// A snapshot states the account's whole state on its date: what it held and
  /// how much cash it had. From that date on, that declared cash is the cash
  /// balance. Transactions dated after the snapshot still accumulate on top of
  /// it, which is what keeps interest, taxes and transfers working.
  ///
  /// Applied as an extra additive term in the cash formula:
  ///
  /// ```text
  /// cash(a, t) = Ini(a) + L(a, t) + Adj(a, t)
  /// Adj(a, t)  = snapshotCash(a, d) - (Ini(a) + L(a, d))
  /// ```
  ///
  /// In holdings mode `d` is the date of the latest snapshot on or before `t`.
  /// In transactions mode it is the selected cash anchor, effective from its
  /// original date. The two ledgers cancel out, leaving
  /// `snapshotCash + the flows posted after d`.
  /// Accounts with no snapshot on or before `t` contribute 0, so every other
  /// account keeps its plain ledger balance.
  ///
  /// The correction is always computed against the unfiltered ledger (skipping
  /// voided and pending rows, as balances do everywhere): it anchors the
  /// account itself, so it is not something a transaction filter can exclude.
  Stream<double> _getSnapshotCashAdjustment({
    Iterable<String>? accountIds,
    required DateTime date,
    bool convertToPreferredCurrency = false,
  }) {
    if (accountIds != null && accountIds.isEmpty) return Stream.value(0.0);

    return db
        .customSelect(
          snapshotCashAdjustmentQuery(
            accountIdsCount: accountIds?.length,
            rateFactor: convertToPreferredCurrency
                ? ' * COALESCE(excRate.exchangeRate, 1)'
                : '',
            rateJoin: convertToPreferredCurrency
                ? _joinAccountAndRate(date)
                : '',
          ),
          readsFrom: {
            db.accounts,
            db.accountSnapshots,
            db.transactions,
            if (convertToPreferredCurrency) db.exchangeRates,
          },
          variables: [
            Variable.withDateTime(date),
            if (convertToPreferredCurrency)
              Variable.withString(const DateTypeConverter().toSql(date)),
            if (accountIds != null)
              for (final id in accountIds) Variable.withString(id),
          ],
        )
        .watchSingleOrNull()
        .map(
          (res) =>
              (res?.data['adjustment'] as num?)?.roundWithDecimals(8) ?? 0.0,
        );
  }

  /// The `SELECT` behind [_getSnapshotCashAdjustment].
  ///
  /// The ledger effect of a transaction on an account mirrors how
  /// [TransactionService.getTransactionsValueBalance] aggregates rows: the
  /// signed value for income / expense / investment, minus the value on the
  /// origin of a transfer, and plus `valueInDestiny` on its destination.
  /// Voided and pending rows never count.
  ///
  /// Parameters, in order: the cut-off date, the same date again when
  /// [rateJoin] is set, then one per account id.
  ///
  /// Exposed so tests (and the `v14.sql` backfill they check) can run the same
  /// query as the app.
  @visibleForTesting
  static String snapshotCashAdjustmentQuery({
    int? accountIdsCount,
    String rateFactor = '',
    String rateJoin = '',
  }) =>
      """
    SELECT COALESCE(SUM(
      (
        acs.cash
        - (CASE WHEN julianday(accounts.date) > julianday(acs.date) THEN 0 ELSE accounts.iniValue END)
        - (${snapshotMovementsSql(account: 'accounts.id', through: 'acs.date')})
      )$rateFactor
    ), 0)
    AS adjustment
    FROM accounts
    JOIN accountSnapshots acs
      ON acs.accountID = accounts.id
     AND acs.id = (${latestSnapshotIdSql('accounts.id', '?', condition: '''
       AND (accounts.trackingMode = 'holdings' OR EXISTS (
         SELECT 1 FROM ferux_settings
         WHERE key = '$snapshotCashAnchorPrefix' || s.id AND value = s.accountID
       ))
     ''')})
    $rateJoin
    WHERE 1 = 1
      ${accountIdsCount != null ? 'AND accounts.id IN (${List.filled(accountIdsCount, '?').join(', ')})' : ''}
    """;

  /// Get the amount of money that some accounts have in a certain period of time,
  /// specified in the [date] param. If the [date] param is null, it will return
  /// the money of the account right now.
  ///
  /// If the [accountIds] param is not specified, the function will return the money of
  /// all the user accounts (closed or not).
  ///
  /// Each account contributes its opening balance, its **cash ledger** (income,
  /// expense, transfers, and investment-type rows), the market value of its
  /// **holdings** and any cash correction from the latest applicable snapshot.
  /// In transactions mode only cash explicitly carried over when switching
  /// modes qualifies ([_getSnapshotCashAdjustment]).
  ///
  /// You can add filters for the transactions that will be taken into account to calculate
  /// this balance, via the [trFilters] param. We will overwrite the accountsIds and the maxDate
  /// param of this filter, based on the other params in this func.
  Stream<double> getAccountsMoney({
    Iterable<String>? accountIds,
    DateTime? date,
    TransactionFilterSet trFilters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = true,
  }) {
    if (accountIds != null && accountIds.isEmpty) {
      return Stream.value(0.0);
    }

    date ??= _endOfToday();

    final hasAccountFilter = accountIds != null;

    // Sum of opening balances for all accounts in scope (including investment).
    final allAccountsInitialAmount = db
        .customSelect(
          """
          SELECT COALESCE(
            SUM(
              CASE WHEN julianday(accounts.date) > julianday(?) THEN 0
              ELSE accounts.iniValue 
                ${convertToPreferredCurrency ? ' * COALESCE(excRate.exchangeRate, 1)' : ''} 
              END
            )
          , 0) 
          AS balance
          FROM accounts
              ${convertToPreferredCurrency ? _joinAccountAndRate(date) : ''}
          WHERE 1 = 1
              ${hasAccountFilter ? 'AND accounts.id IN (${List.filled(accountIds.length, '?').join(', ')})' : ''} 
          """,
          readsFrom: {
            db.accounts,
            if (convertToPreferredCurrency) db.exchangeRates,
          },
          variables: [
            Variable.withDateTime(date),
            if (convertToPreferredCurrency)
              Variable.withString(const DateTypeConverter().toSql(date)),
            if (accountIds != null)
              for (final id in accountIds) Variable.withString(id),
          ],
        )
        .watchSingleOrNull()
        .map((res) {
          if (res?.data != null) {
            return (res!.data['balance'] as num).roundWithDecimals(8);
          }

          return 0.0;
        });

    final statusFiltered = trFilters.copyWith(
      status: TransactionStatus.getStatusThatCountsForStats(trFilters.status),
    );

    final allAccountsTransactionsBalance = TransactionService.instance
        .getTransactionsValueBalance(
          includeMaxDate: true,
          filters: statusFiltered.copyWith(
            maxDate: date,
            accountsIDs: accountIds,
          ),
          convertToPreferredCurrency: convertToPreferredCurrency,
          exchDate: date,
        );

    final holdingsMarket = HoldingService.instance.getHoldingsMarketValue(
      accountIds: accountIds,
      convertToPreferred: convertToPreferredCurrency,
      date: date,
    );

    final snapshotAnchors = _getSnapshotCashAdjustment(
      accountIds: accountIds,
      date: date,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );

    return Rx.combineLatest4(
      allAccountsInitialAmount,
      allAccountsTransactionsBalance,
      holdingsMarket,
      snapshotAnchors,
      (double ini, double tr, double holdings, double anchors) =>
          ini + tr + holdings + anchors,
    );
  }

  /// Relative change in combined account balance between two dates: fraction
  /// `(end - start) / |start|` in the same sense as [getAccountsMoney] (e.g.
  /// `0.05` means +5% when formatted as a percent). Dividing by the absolute
  /// value keeps the sign of the change when the balance is negative (debts).
  ///
  /// If the starting balance is zero (or numerically near zero), returns `0.0`
  /// when the ending balance is also near zero, otherwise `double.nan`.
  ///
  /// The period includes [startDate] and excludes [endDate]. Without dates,
  /// compare the earliest opening balance with the end of today.
  ///
  /// [trFilters] is applied except [TransactionFilterSet.accountsIDs], which is
  /// overwritten from [accounts].
  Stream<double> getAccountsBalanceRelativeChange({
    required List<Account> accounts,
    DateTime? startDate,
    DateTime? endDate,
    TransactionFilterSet trFilters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = true,
  }) {
    if (accounts.isEmpty) return Stream.value(0);

    final opening =
        startDate?.balanceBeforeBoundary ?? accounts.map((e) => e.date).min;
    final closing = endDate?.balanceBeforeBoundary ?? _endOfToday();

    final Iterable<String> accountIds = accounts.map((e) => e.id);

    final overwrittenFilters = trFilters.copyWith(
      accountsIDs: accountIds.toList(),
    );

    final accountsBalanceStartPeriod = getAccountsMoney(
      accountIds: accountIds,
      date: opening,
      trFilters: overwrittenFilters,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );

    final accountsBalanceEndPeriod = getAccountsMoney(
      accountIds: accountIds,
      date: closing,
      trFilters: overwrittenFilters,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );

    return Rx.combineLatest(
      [accountsBalanceStartPeriod, accountsBalanceEndPeriod],
      (res) {
        final startBalance = res[0];
        final finalBalance = res[1];

        const eps = 1e-10;
        if (startBalance.abs() < eps) {
          return finalBalance.abs() < eps ? 0.0 : double.nan;
        }

        return (finalBalance - startBalance) / startBalance.abs();
      },
    );
  }

  /// Use [getAccountsBalanceRelativeChange] — same implementation; this name was misleading.
  @Deprecated('Use getAccountsBalanceRelativeChange')
  Stream<double> getAccountsMoneyVariation({
    required List<Account> accounts,
    DateTime? startDate,
    DateTime? endDate,
    TransactionFilterSet trFilters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = true,
  }) {
    return getAccountsBalanceRelativeChange(
      accounts: accounts,
      startDate: startDate,
      endDate: endDate,
      trFilters: trFilters,
      convertToPreferredCurrency: convertToPreferredCurrency,
    );
  }
}
