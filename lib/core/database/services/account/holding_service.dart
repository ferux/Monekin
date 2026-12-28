import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/services/account/security_service.dart';
import 'package:monekin/core/database/services/account/snapshot_cash.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/holding.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';
import 'package:monekin/core/services/market_data/market_data_service.dart';
import 'package:monekin/core/utils/uuid.dart';
import 'package:rxdart/rxdart.dart';

part 'portfolio_refresh.dart';

class InsufficientUnitsException implements Exception {
  const InsufficientUnitsException();
}

class FutureTradeException implements Exception {
  const FutureTradeException();
}

class SnapshotTradePostingException implements Exception {
  const SnapshotTradePostingException();
}

/// Keep the displayed quantity separate from rounding error and a restored
/// sale's existing shortfall. Neither becomes additional units in the ledger.
class SaleLimit {
  const SaleLimit._(this.units, this._roundoff, this._existingShortfall);

  final double units;
  final double _roundoff;
  final double _existingShortfall;

  bool allows(double quantity) => HoldingService.canSell(
    quantity,
    units + _existingShortfall,
    roundoff: _roundoff,
  );
}

/// Manages [holdings] (positions of a [security] inside an account) using a
/// weighted-average cost basis, and records the matching cash trades.
class HoldingService {
  final AppDB db;
  final DateTime Function() _now;
  final ExchangeRateService _exchangeRates;
  final SecurityService _securities;

  HoldingService._(this.db)
    : _now = DateTime.now,
      _exchangeRates = ExchangeRateService.instance,
      _securities = SecurityService.instance;
  static final HoldingService instance = HoldingService._(AppDB.instance);

  /// Creates a service bound to a specific (test) database.
  HoldingService.forTesting(
    this.db, {
    ExchangeRateService? exchangeRates,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now,
       _exchangeRates = exchangeRates ?? ExchangeRateService.forTesting(db),
       _securities = SecurityService.forTesting(db);

  // Double precision error is proportional to the operands. After a near-total
  // sale the residual alone is too small to estimate that error.
  static const _epsilon = 2.220446049250313e-16;
  static const _nextRoundoff = '(r.roundoff + (r.qty + ABS(t.q)) * $_epsilon)';

  static bool _withinLimit(
    double amount,
    double limit, {
    double roundoff = 0,
  }) => limit > 0 && amount - limit <= roundoff + (limit + amount) * _epsilon;

  static bool canSell(
    double quantity,
    double available, {
    double roundoff = 0,
  }) =>
      quantity.isFinite &&
      quantity > 0 &&
      _withinLimit(quantity, available, roundoff: roundoff);

  static const _postedTradeSql = '''
    t.type = 'N' AND t.securityID IS NOT NULL
      AND t.intervalPeriod IS NULL
      AND (t.status IS NULL OR t.status NOT IN ('V', 'P'))
  ''';

  // One chronology for limits, validation, current positions and valuation.
  // At the same instant, buys fund sales regardless of their IDs.
  static String _tradeReplaySql(
    String tradeFilter, {
    bool fullHistory = false,
  }) =>
      '''
      WITH RECURSIVE posted AS (
        SELECT t.id, t.accountID, t.securityID, t.date, t.quantity, t.pricePerUnit
        FROM transactions t
        ${fullHistory ? '' : "JOIN accounts a ON a.id = t.accountID AND a.trackingMode = 'transactions'"}
        WHERE $_postedTradeSql
          $tradeFilter
      ),
      trades AS (
        SELECT id, accountID, securityID, julianday(date) AS instant,
          COALESCE(quantity, 0) AS q,
          COALESCE(pricePerUnit, 0) AS p,
          ROW_NUMBER() OVER (
            PARTITION BY accountID, securityID ORDER BY julianday(date), quantity < 0, id
          ) AS rn
        FROM posted
        ${fullHistory ? '' : 'WHERE julianday(date) <= julianday(?1)'}
      ),
      -- Track the shortfall of each sale separately from the displayed quantity.
      replay(accountID, securityID, rn, qty, avgCost, shortfall, roundoff) AS (
        SELECT accountID, securityID, rn,
               MAX(q, 0), CASE WHEN q > 0 THEN p ELSE 0 END, MAX(-q, 0),
               MAX(q, 0) * $_epsilon
        FROM trades WHERE rn = 1
        UNION ALL
        SELECT t.accountID, t.securityID, t.rn,
               CASE WHEN t.q >= 0 OR r.qty + t.q > $_nextRoundoff
                    THEN r.qty + t.q ELSE 0 END,
               CASE WHEN t.q > 0
                    THEN ((r.qty * r.avgCost) + (t.q * t.p)) / (r.qty + t.q)
                    ELSE r.avgCost END,
               CASE WHEN r.qty = 0 THEN MAX(-t.q, 0)
                    WHEN -(r.qty + t.q) > $_nextRoundoff
                    THEN -(r.qty + t.q) ELSE 0 END,
               CASE WHEN r.qty = 0 THEN MAX(t.q, 0) * $_epsilon
                    WHEN r.qty + t.q <= $_nextRoundoff THEN 0
                    ELSE $_nextRoundoff END
        FROM replay r
        JOIN trades t ON t.accountID = r.accountID
                     AND t.securityID = r.securityID
                     AND t.rn = r.rn + 1
      ),
      tradedPosition AS (
        SELECT accountID, securityID, qty, avgCost FROM (
          SELECT accountID, securityID, qty, avgCost,
                 ROW_NUMBER() OVER (
                   PARTITION BY accountID, securityID ORDER BY rn DESC
                 ) AS isLast
          FROM replay
        ) WHERE isLast = 1
      )
      ''';

  Selectable<QueryRow> _positionsAt(
    DateTime at, {
    String? accountId,
    String? securityId,
  }) {
    final variables = <Variable>[
      Variable.withDateTime(at),
      if (accountId != null) Variable.withString(accountId),
      if (securityId != null) Variable.withString(securityId),
    ];
    String scope(String alias) => [
      if (accountId != null) 'AND $alias.accountID = ?2',
      if (securityId != null) 'AND $alias.securityID = ?${variables.length}',
    ].join(' ');

    return db.customSelect(
      '''
      ${_tradeReplaySql(scope('t'))},
      positions AS (
        SELECT h.id, h.accountID, h.securityID, h.quantity, h.avgCostPrice
        FROM holdings h
        WHERE NOT EXISTS (
          SELECT 1 FROM posted t
          WHERE t.accountID = h.accountID AND t.securityID = h.securityID
        ) ${scope('h')}
        UNION ALL
        SELECT COALESCE(h.id, p.accountID || ':' || p.securityID),
               p.accountID, p.securityID, p.qty, p.avgCost
        FROM tradedPosition p
        LEFT JOIN holdings h ON h.accountID = p.accountID AND h.securityID = p.securityID
        WHERE p.qty > 0
      )
      SELECT s.*, p.id AS holdingId, p.accountID, p.securityID, p.quantity, p.avgCostPrice
      FROM positions p LEFT JOIN securities s ON s.id = p.securityID
    ''',
      variables: variables,
      readsFrom: {db.holdings, db.transactions, db.accounts, db.securities},
    );
  }

  HoldingInDB _position(QueryRow row) => HoldingInDB(
    id: row.read<String>('holdingId'),
    accountID: row.read<String>('accountID'),
    securityID: row.read<String>('securityID'),
    quantity: row.read<double>('quantity'),
    avgCostPrice: row.read<double>('avgCostPrice'),
  );

  // Only legacy posted trades need a wake-up. A new subscription (including
  // after reopening a backup) always starts from the actual current instant.
  Stream<DateTime> _tradeInstants({
    Iterable<String>? accountIds,
    String? securityId,
  }) {
    final t = db.transactions;
    final a = db.accounts;
    final dates =
        db.selectOnly(t).join([
            innerJoin(a, a.id.equalsExp(t.accountID), useColumns: false),
          ])
          ..addColumns([t.date])
          ..where(
            t.type.equalsValue(TransactionType.investment) &
                t.securityID.isNotNull() &
                _countsAsTrade(t) &
                a.trackingMode.equalsValue(AccountTrackingMode.transactions) &
                t.date.julianday.isBiggerThan(
                  Variable.withDateTime(_now()).julianday,
                ),
          );
    if (accountIds != null) dates.where(t.accountID.isIn(accountIds));
    if (securityId != null) dates.where(t.securityID.equals(securityId));

    return dates.watch().switchMap((rows) {
      final times = rows.map((row) => row.read(t.date)!).sorted();
      return Stream<DateTime>.multi((events) {
        Timer? timer;
        void publish() {
          final now = _now();
          events.add(now);
          final next = times.firstWhereOrNull((date) => date.isAfter(now));
          if (next != null) timer = Timer(next.difference(now), publish);
        }

        events.onCancel = () => timer?.cancel();
        publish();
      });
    });
  }

  Stream<List<HoldingWithSecurity>> _watchHoldings({
    String? accountId,
    String? securityId,
  }) {
    return _tradeInstants(
          accountIds: accountId == null ? null : [accountId],
          securityId: securityId,
        )
        .switchMap(
          (at) => _positionsAt(
            at,
            accountId: accountId,
            securityId: securityId,
          ).watch(),
        )
        .map(
          (rows) => [
            for (final row in rows)
              if (row.data['id'] != null)
                HoldingWithSecurity(
                  holding: _position(row),
                  security: db.securities.map(row.data),
                ),
          ],
        );
  }

  Stream<List<HoldingWithSecurity>> getHoldingsForAccount(String accountId) =>
      _watchHoldings(accountId: accountId);

  Stream<List<HoldingWithSecurity>> getAllHoldings() => _watchHoldings();

  Stream<List<({HoldingWithSecurity data, Account account})>>
  getHoldingsForSecurity(String securityId) {
    return _watchHoldings(securityId: securityId).switchMap((positions) {
      final byAccount = {for (final p in positions) p.holding.accountID: p};
      final query = db.select(db.accounts).join([
        innerJoin(
          db.currencies,
          db.currencies.code.equalsExp(db.accounts.currencyId),
        ),
      ])..where(db.accounts.id.isIn(byAccount.keys));

      return query.watch().map(
        (rows) => [
          for (final row in rows)
            (
              data: byAccount[row.readTable(db.accounts).id]!,
              account: Account.fromDB(
                row.readTable(db.accounts),
                row.readTable(db.currencies),
              ),
            ),
        ],
      );
    });
  }

  Selectable<HoldingInDB> _positionAt(
    DateTime at,
    String accountId,
    String securityId,
  ) => _positionsAt(
    at,
    accountId: accountId,
    securityId: securityId,
  ).map(_position);

  Stream<HoldingInDB?> getHolding(String accountId, String securityId) {
    return _tradeInstants(
      accountIds: [accountId],
      securityId: securityId,
    ).switchMap(
      (at) => _positionAt(at, accountId, securityId).watchSingleOrNull(),
    );
  }

  /// Whether an account holds anything that only makes sense in an investment
  /// account: positions, trades (type `'N'`) or portfolio snapshots.
  ///
  /// Turning such an account back into a money one would keep those rows
  /// counting towards its balance with no UI left to see or edit them, so the
  /// account type is locked while this is `true`.
  Stream<bool> hasInvestmentRecords(String accountId) {
    return db
        .customSelect(
          '''
          SELECT EXISTS(
            SELECT 1 FROM holdings WHERE accountID = ?1
            UNION ALL
            SELECT 1 FROM accountSnapshots WHERE accountID = ?1
            UNION ALL
            SELECT 1 FROM transactions WHERE accountID = ?1 AND type = 'N'
          ) AS hasRecords
          ''',
          variables: [Variable.withString(accountId)],
          readsFrom: {db.holdings, db.accountSnapshots, db.transactions},
        )
        .watchSingle()
        .map((row) => row.read<int>('hasRecords') == 1);
  }

  SimpleSelectStatement<Holdings, HoldingInDB> _selectHolding(
    String accountId,
    String securityId,
  ) {
    return db.select(db.holdings)..where(
      (tbl) =>
          tbl.accountID.equals(accountId) & tbl.securityID.equals(securityId),
    );
  }

  /// Total market value of holdings **as of [date]** (defaults to now),
  /// converted as requested.
  ///
  /// The value is time-aware and reflects the full position history, not just
  /// the securities currently held (see [_watchPositionValuations]). For each
  /// position the quantity held at [date] and the security's price at [date] are
  /// used, so historical charts reflect both the position size and the price at
  /// that point in time.
  ///
  /// Conversion:
  /// - [convertToPreferred] `true`: every position is converted to the user's
  ///   preferred currency.
  /// - else if [convertToCurrency] is set: converted to that currency.
  /// - else: summed raw (in each security's own currency).
  Stream<double> getHoldingsMarketValue({
    Iterable<String>? accountIds,
    String? convertToCurrency,
    bool convertToPreferred = false,
    DateTime? date,
  }) {
    if (accountIds != null && accountIds.isEmpty) return Stream.value(0.0);

    return _watchPositionValuations(
      date: date,
      accountIds: accountIds,
    ).switchMap((rows) {
      // Group the raw market value by currency, then convert per currency.
      final byCurrency = <String, double>{};
      for (final r in rows) {
        final market = r.quantity * r.price;
        if (market == 0) continue;
        byCurrency.update(
          r.currencyId,
          (v) => v + market,
          ifAbsent: () => market,
        );
      }

      if (byCurrency.isEmpty) return Stream.value(0.0);

      final streams = byCurrency.entries.map((e) {
        if (convertToPreferred) {
          return ExchangeRateService.instance
              .calculateExchangeRateToPreferredCurrency(
                amount: e.value,
                fromCurrency: e.key,
                date: date,
              );
        }

        if (convertToCurrency != null && e.key != convertToCurrency) {
          return ExchangeRateService.instance.calculateExchangeRate(
            fromCurrency: e.key,
            toCurrency: convertToCurrency,
            amount: e.value,
            date: date,
          );
        }

        return Stream.value(e.value);
      }).toList();

      return Rx.combineLatestList(
        streams,
      ).map((values) => values.fold<double>(0, (a, b) => a + b));
    });
  }

  /// Adds up the market value and cost basis of [valuations], converting each
  /// security currency to [toCurrency] at the rate of [date], and counts the
  /// open positions.
  Stream<({double market, double cost, int positions})> sumValuationsIn(
    Iterable<HoldingValuationAtDate> valuations,
    String toCurrency, {
    DateTime? date,
  }) {
    final codes = (valuations.map((v) => v.currencyId).toSet()
      ..remove(toCurrency)).toList();

    if (codes.isEmpty) return Stream.value(sumValuations(valuations, (_) => 1));

    return Rx.combineLatestList(
      codes.map(
        (code) => _exchangeRates.calculateExchangeRate(
          fromCurrency: code,
          toCurrency: toCurrency,
          date: date,
        ),
      ),
    ).map((rates) {
      final byCode = Map.fromIterables(codes, rates);
      return sumValuations(valuations, (code) => byCode[code] ?? 1);
    });
  }

  /// The sum behind [sumValuationsIn], with [rateOf] giving the rate from a
  /// security currency to the target one.
  @visibleForTesting
  static ({double market, double cost, int positions}) sumValuations(
    Iterable<HoldingValuationAtDate> valuations,
    double Function(String currencyId) rateOf,
  ) {
    var market = 0.0;
    var cost = 0.0;

    for (final v in valuations) {
      final rate = rateOf(v.currencyId);
      market += v.market * rate;
      cost += v.cost * rate;
    }

    return (
      market: market,
      cost: cost,
      positions: valuations.where((v) => v.market != 0).length,
    );
  }

  /// Reconstructs the quantity, price and average cost of **every position that
  /// has ever existed** (per account/security) as of [date], branched by the
  /// account's [AccountTrackingMode]. This is the single source of truth for
  /// time-aware valuation and composition:
  ///
  /// - The universe of positions comes from the account's *activity*, not the
  ///   current `holdings` table, so a security sold before [date] still shows
  ///   its value on any earlier date:
  ///   - `transactions` mode: every security traded (type 'N') up to [date].
  ///   - `holdings` mode: every security appearing in any snapshot.
  /// - Quantity/avg-cost at [date]:
  ///   - `transactions`: the trades up to [date] replayed in order, exactly as
  ///     [recomputeHolding] does, so the average cost is the one of the
  ///     position still open (a position that is closed and bought again starts
  ///     its cost basis from scratch).
  ///   - `holdings`: the position taken from the most recent snapshot on or
  ///     before [date] (0 if the security is absent from that snapshot, i.e. it
  ///     was removed).
  /// - Price at [date]: latest `securityPrices` observation on or before
  ///   [date], falling back to the security's current price.
  Stream<
    List<
      ({
        String accountId,
        String securityId,
        String securityName,
        SecurityType securityType,
        String currencyId,
        double quantity,
        double price,
        double avgCost,
      })
    >
  >
  _watchPositionValuations({DateTime? date, Iterable<String>? accountIds}) {
    if (date == null) {
      return _tradeInstants(accountIds: accountIds).switchMap(
        (at) => _watchPositionValuations(date: at, accountIds: accountIds),
      );
    }

    // ?1 is the date; ?2.. are the (optional) account ids. Numbered parameters
    // let the same value be referenced from several places in the query.
    final accountIdPlaceholders = accountIds == null
        ? ''
        : List.generate(accountIds.length, (i) => '?${i + 2}').join(', ');
    final tradesAccountFilter = accountIds == null
        ? ''
        : 'AND t.accountID IN ($accountIdPlaceholders)';
    final accountFilter = accountIds == null
        ? ''
        : 'WHERE u.accountID IN ($accountIdPlaceholders)';

    final sql =
        '''
      ${_tradeReplaySql(tradesAccountFilter)},
      universe AS (
        SELECT accountID, securityID FROM tradedPosition
        UNION
        SELECT acs.accountID AS accountID, hs.securityID AS securityID
        FROM accountSnapshots acs
        JOIN holdingSnapshots hs ON hs.snapshotID = acs.id
        JOIN accounts a ON a.id = acs.accountID
        WHERE a.trackingMode = 'holdings'
      )
      SELECT
        u.accountID AS accountId,
        u.securityID AS securityId,
        s.name AS securityName,
        s.type AS securityType,
        s.currencyId AS currencyId,
        (CASE a.trackingMode
           WHEN 'holdings' THEN COALESCE((
               SELECT hs.quantity FROM holdingSnapshots hs
               JOIN accountSnapshots acs ON acs.id = hs.snapshotID
               WHERE acs.accountID = u.accountID AND hs.securityID = u.securityID
                 AND acs.id = (${latestSnapshotIdSql('u.accountID', '?1')})
           ), 0)
           ELSE COALESCE(tp.qty, 0)
         END) AS quantity,
        COALESCE(
          (SELECT sph.price FROM securityPrices sph
            WHERE sph.securityID = u.securityID AND sph.date <= ?1
            ORDER BY sph.date DESC LIMIT 1),
          s.currentPrice, 0) AS price,
        (CASE a.trackingMode
           WHEN 'holdings' THEN COALESCE((
               SELECT hs.avgCostPrice FROM holdingSnapshots hs
               JOIN accountSnapshots acs ON acs.id = hs.snapshotID
               WHERE acs.accountID = u.accountID AND hs.securityID = u.securityID
                 AND acs.id = (${latestSnapshotIdSql('u.accountID', '?1')})
           ), 0)
           ELSE COALESCE(tp.avgCost, 0)
         END) AS avgCost
      FROM universe u
      JOIN accounts a ON a.id = u.accountID
      JOIN securities s ON s.id = u.securityID
      LEFT JOIN tradedPosition tp ON tp.accountID = u.accountID
                                 AND tp.securityID = u.securityID
      $accountFilter
      ''';

    final variables = <Variable>[
      Variable.withDateTime(date),
      if (accountIds != null)
        for (final id in accountIds) Variable.withString(id),
    ];

    return db
        .customSelect(
          sql,
          variables: variables,
          readsFrom: {
            db.holdings,
            db.securities,
            db.accounts,
            db.transactions,
            db.accountSnapshots,
            db.holdingSnapshots,
            db.securityPrices,
          },
        )
        .watch()
        .map(
          (rows) => rows
              .map(
                (r) => (
                  accountId: r.read<String>('accountId'),
                  securityId: r.read<String>('securityId'),
                  securityName: r.read<String>('securityName'),
                  securityType: SecurityType.values.byName(
                    r.read<String>('securityType'),
                  ),
                  currencyId: r.read<String>('currencyId'),
                  quantity: (r.data['quantity'] as num?)?.toDouble() ?? 0.0,
                  price: (r.data['price'] as num?)?.toDouble() ?? 0.0,
                  avgCost: (r.data['avgCost'] as num?)?.toDouble() ?? 0.0,
                ),
              )
              .toList(),
        );
  }

  /// Buy [quantity] units at [pricePerUnit]: increases the position (recomputing
  /// the weighted-average cost) and records a cash-out investment transaction.
  ///
  /// The position and the trade are written in a single transaction, so the
  /// quantity and the ledger can never diverge.
  Future<void> buy({
    required String accountId,
    required String securityId,
    required double quantity,
    required double pricePerUnit,
    DateTime? date,
    String? title,
    String? notes,
  }) async {
    if (quantity <= 0) return;

    final tradeDate = date ?? DateTime.now();

    await db.transaction(() async {
      await validateTradePosting(accountId, tradeDate);
      await _recordTrade(
        accountId: accountId,
        securityId: securityId,
        quantity: quantity,
        pricePerUnit: pricePerUnit,
        cashDelta: -(quantity * pricePerUnit),
        date: tradeDate,
        title: title,
        notes: notes,
      );

      await recomputeHolding(accountId: accountId, securityId: securityId);
    });
  }

  /// Sell [quantity] units at [pricePerUnit]: reduces the position (keeping the
  /// average cost) and records a cash-in investment transaction.
  ///
  /// Does nothing when the position does not exist or when [quantity] is larger
  /// than the units held: writing the trade anyway would leave the ledger and
  /// the position out of sync. Callers are expected to validate this first.
  ///
  /// The position and the trade are written in a single transaction, so the
  /// quantity and the ledger can never diverge.
  Future<void> sell({
    required String accountId,
    required String securityId,
    required double quantity,
    required double pricePerUnit,
    DateTime? date,
    String? title,
    String? notes,
  }) async {
    if (quantity <= 0) return;

    final tradeDate = date ?? DateTime.now();

    await db.transaction(() async {
      await validateTradePosting(accountId, tradeDate);
      final limit = await saleLimit(
        accountId: accountId,
        securityId: securityId,
        date: tradeDate,
      );
      if (!limit.allows(quantity)) return;

      await _recordTrade(
        accountId: accountId,
        securityId: securityId,
        quantity: -quantity,
        pricePerUnit: pricePerUnit,
        cashDelta: quantity * pricePerUnit,
        date: tradeDate,
        title: title,
        notes: notes,
      );

      await recomputeHolding(accountId: accountId, securityId: securityId);
    });
  }

  /// Directly sets a position's quantity and average cost without moving cash.
  Future<void> setHolding({
    required String accountId,
    required String securityId,
    required double quantity,
    required double avgCostPrice,
  }) async {
    final existing = await _selectHolding(
      accountId,
      securityId,
    ).getSingleOrNull();

    if (existing == null) {
      if (quantity <= 0) return;
      await db
          .into(db.holdings)
          .insert(
            HoldingInDB(
              id: generateUUID(),
              accountID: accountId,
              securityID: securityId,
              quantity: quantity,
              avgCostPrice: avgCostPrice,
            ),
          );
      return;
    }

    if (quantity <= 0) {
      await (db.delete(
        db.holdings,
      )..where((t) => t.id.equals(existing.id))).go();
      return;
    }

    await (db.update(
      db.holdings,
    )..where((t) => t.id.equals(existing.id))).write(
      HoldingsCompanion(
        quantity: Value(quantity),
        avgCostPrice: Value(avgCostPrice),
      ),
    );
  }

  /// Trades that move a position. Recurrent rules (not paid yet) and pending or
  /// voided trades are left out, as they don't move cash either.
  static Expression<bool> _countsAsTrade(Transactions t) =>
      t.intervalPeriod.isNull() &
      (t.status.isNull() |
          t.status.isNotInValues([
            TransactionStatus.voided,
            TransactionStatus.pending,
          ]));

  /// Read the persisted mode inside the write transaction. Conversion writes
  /// its zero-cash opening position separately before the account mode changes.
  Future<void> validateTradePosting(
    String accountId,
    DateTime date, {
    DateTime? previouslyPostedAt,
  }) async {
    if (previouslyPostedAt?.isAtSameMomentAs(date) == true) return;

    final account = await (db.select(
      db.accounts,
    )..where((row) => row.id.equals(accountId))).getSingle();
    if (account.trackingMode == AccountTrackingMode.holdings) {
      final now = _now();
      if (previouslyPostedAt == null || previouslyPostedAt.isAfter(now)) {
        throw const SnapshotTradePostingException();
      }

      // Use the cash balance's exact boundary. Only postings strictly after
      // the effective snapshot contribute cash on top of its recorded amount.
      final crossing = await db
          .customSelect(
            '''
        SELECT 1 FROM accountSnapshots anchor
        WHERE anchor.id = (${latestSnapshotIdSql('?1', '?2')})
          AND (julianday(?3) > julianday(anchor.date))
           <> (julianday(?4) > julianday(anchor.date))
        ''',
            variables: [
              Variable.withString(accountId),
              Variable.withDateTime(now),
              Variable.withDateTime(previouslyPostedAt),
              Variable.withDateTime(date),
            ],
          )
          .getSingleOrNull();
      if (crossing != null) throw const SnapshotTradePostingException();
    }
    validateTradeDate(date);
  }

  /// New postings must already be effective. Scheduled trades stay pending.
  static void validateTradeDate(DateTime date) {
    if (date.isAfter(DateTime.now())) throw const FutureTradeException();
  }

  /// When editing a sale, omit its old row and reserve the minimum balance
  /// from the proposed sale instant through the remaining posted trades.
  Future<double> availableUnitsForSale({
    required String accountId,
    required String securityId,
    required DateTime date,
    String? editingId,
  }) async => (await saleLimit(
    accountId: accountId,
    securityId: securityId,
    date: date,
    editingId: editingId,
  )).units;

  Future<SaleLimit> saleLimit({
    required String accountId,
    required String securityId,
    required DateTime date,
    String? editingId,
  }) async {
    final replay = await _replayTrades(
      accountId,
      securityId,
      saleDate: date,
      editingId: editingId,
    );
    final existing = editingId == null
        ? 0.0
        : (await saleShortfalls(accountId, securityId))[editingId] ?? 0.0;

    return SaleLimit._(replay.available, replay.roundoff, existing);
  }

  Future<
    ({
      double quantity,
      double avgCost,
      double available,
      double roundoff,
      Map<String, double> shortfalls,
    })
  >
  _replayTrades(
    String accountId,
    String securityId, {
    DateTime? saleDate,
    String? editingId,
  }) async {
    // The pair is explicit, including when switching tracking modes before
    // the account row itself has been updated.
    final replay = _tradeReplaySql(
      'AND t.accountID = ?2 AND t.securityID = ?3 '
      '${editingId == null ? '' : 'AND t.id <> ?5'}',
      fullHistory: true,
    );
    final now = _now();
    final cutoff = saleDate != null && saleDate.isBefore(now) ? saleDate : now;

    // A legacy posted trade can be in the future. Check its funding as well,
    // but never put its units into the current balance ahead of time.
    final rows = await db
        .customSelect(
          '''
          $replay
          SELECT t.id, r.qty, r.avgCost, r.shortfall, r.roundoff,
                 t.instant <= julianday(?1) AS effective,
                 t.instant > julianday(?4) AS later
          FROM replay r JOIN trades t ON t.rn = r.rn
          ORDER BY r.rn
          ''',
          variables: [
            Variable.withDateTime(now),
            Variable.withString(accountId),
            Variable.withString(securityId),
            Variable.withDateTime(cutoff),
            if (editingId != null) Variable.withString(editingId),
          ],
        )
        .get();

    QueryRow? current;
    var quantity = 0.0;
    var roundoff = 0.0;
    var limit = double.infinity;
    var limitRoundoff = 0.0;
    final shortfalls = <String, double>{};
    for (final row in rows) {
      if (row.read<bool>('later') && quantity < limit) {
        limit = quantity;
        limitRoundoff = roundoff;
      }
      quantity = row.read<double>('qty');
      roundoff = row.read<double>('roundoff');
      if (row.read<bool>('effective')) current = row;

      final missing = row.read<double>('shortfall');
      if (missing > 0) shortfalls[row.read<String>('id')] = missing;
    }

    return (
      quantity: current?.read<double>('qty') ?? 0.0,
      avgCost: current?.read<double>('avgCost') ?? 0.0,
      available: quantity < limit ? quantity : limit,
      roundoff: quantity < limit ? roundoff : limitRoundoff,
      shortfalls: shortfalls,
    );
  }

  Future<Map<String, double>> saleShortfalls(
    String accountId,
    String securityId,
  ) async => (await _replayTrades(accountId, securityId)).shortfalls;

  /// A restored ledger may already contain an uncovered sale. Permit repairs
  /// that leave each existing shortfall unchanged or smaller. Pass
  /// [updateHolding] as false for accounts that mirror a snapshot.
  Future<void> recomputeHolding({
    required String accountId,
    required String securityId,
    Map<String, double>? previousShortfalls,
    bool updateHolding = true,
  }) async {
    final replay = await _replayTrades(accountId, securityId);
    if (previousShortfalls != null) {
      for (final entry in replay.shortfalls.entries) {
        final previous = previousShortfalls[entry.key] ?? 0;
        if (!_withinLimit(entry.value, previous)) {
          throw const InsufficientUnitsException();
        }
      }
    }

    if (!updateHolding) return;

    await setHolding(
      accountId: accountId,
      securityId: securityId,
      quantity: replay.quantity,
      avgCostPrice: replay.avgCost,
    );
  }

  /// Per-holding valuation **as of [date]** (defaults to now), for date-aware
  /// breakdowns like the portfolio composition chart. Reflects the full position
  /// history (see [_watchPositionValuations]); [HoldingValuationAtDate.market]
  /// and `cost` are in the security currency (convert to the preferred currency
  /// at the call site).
  Stream<List<HoldingValuationAtDate>> getHoldingValuationsAtDate([
    DateTime? date,
    Iterable<String>? accountIds,
  ]) {
    if (accountIds != null && accountIds.isEmpty) {
      return Stream.value(const []);
    }

    return _watchPositionValuations(date: date, accountIds: accountIds).map(
      (rows) => rows
          .map(
            (r) => HoldingValuationAtDate(
              accountId: r.accountId,
              securityId: r.securityId,
              securityName: r.securityName,
              securityType: r.securityType,
              currencyId: r.currencyId,
              market: r.quantity * r.price,
              cost: r.quantity * r.avgCost,
            ),
          )
          .toList(),
    );
  }

  // ---------------------------------------------------------------------------
  // Holdings-mode portfolio snapshots
  //
  // A snapshot is the complete portfolio photo for a date (accountSnapshots),
  // grouping zero or more position rows (holdingSnapshots). The most recent
  // snapshot on or before "now" is mirrored into the `holdings` table so the
  // rest of the app keeps reading the current positions.
  // ---------------------------------------------------------------------------

  /// All portfolio snapshots for an account, newest first, each joined with its
  /// positions and their securities.
  Stream<List<AccountSnapshotWithPositions>> getAccountSnapshots(
    String accountId,
  ) {
    final headersStream =
        (db.select(db.accountSnapshots)
              ..where((tbl) => tbl.accountID.equals(accountId))
              ..orderBy([
                (tbl) => OrderingTerm.desc(tbl.date.julianday),
                (tbl) => OrderingTerm.desc(tbl.date),
              ]))
            .watch();

    final positionsQuery = db.select(db.holdingSnapshots).join([
      innerJoin(
        db.securities,
        db.securities.id.equalsExp(db.holdingSnapshots.securityID),
      ),
      innerJoin(
        db.accountSnapshots,
        db.accountSnapshots.id.equalsExp(db.holdingSnapshots.snapshotID),
      ),
    ])..where(db.accountSnapshots.accountID.equals(accountId));

    final valuations = db
        .customSelect(
          '''
      SELECT p.*, c.* FROM ferux_snapshot_prices p
      JOIN accountSnapshots s ON s.id = p.snapshot_id
      LEFT JOIN currencies c ON c.code = p.account_currency
      WHERE s.accountID = ?
    ''',
          variables: [Variable.withString(accountId)],
          readsFrom: {db.accountSnapshots, db.currencies},
        )
        .watch();

    return Rx.combineLatest3(
      headersStream,
      positionsQuery.watch(),
      valuations,
      (
        List<AccountSnapshotInDB> headers,
        List<TypedResult> positionRows,
        List<QueryRow> quoteRows,
      ) {
        final prices = <(String, String), SnapshotPrice>{};
        final currencies = <String, CurrencyInDB>{};
        for (final row in quoteRows) {
          final id = row.read<String>('snapshot_id');
          if (row.data['code'] != null) {
            currencies.putIfAbsent(id, () => db.currencies.map(row.data));
          }
          prices[(id, row.read<String>('security_id'))] = (
            price: row.read<double>('price'),
            rate: row.read<double>('rate'),
            securityCurrency: row.read<String>('security_currency'),
            accountCurrency: row.read<String>('account_currency'),
            inferred: row.read<int>('currencies_inferred') == 1,
          );
        }

        final bySnapshot = <String, List<SnapshotPosition>>{};

        for (final row in positionRows) {
          final holding = row.readTable(db.holdingSnapshots);
          final position = SnapshotPosition(
            row: holding,
            valuation: prices[(holding.snapshotID, holding.securityID)],
            security: row.readTable(db.securities),
          );
          bySnapshot
              .putIfAbsent(position.row.snapshotID, () => [])
              .add(position);
        }

        return headers
            .map(
              (h) => AccountSnapshotWithPositions(
                snapshot: h,
                savedCurrency: currencies[h.id],
                positions: bySnapshot[h.id] ?? [],
              ),
            )
            .toList();
      },
    );
  }

  /// Gross capital added to holdings-mode accounts through snapshots in the
  /// selected range.
  ///
  /// The first snapshot of each account is its opening position and is not
  /// treated as a contribution. Later snapshots are compared position by
  /// position with their predecessor. Only positive cost-basis changes count,
  /// so sales and market-price changes do not reduce or inflate the result.
  Stream<double> getSnapshotInvestmentContributions({
    required Iterable<String> accountIds,
    required DateTime minDate,
    required DateTime maxDate,
    bool convertToPreferred = true,
  }) {
    final ids = accountIds.toList();
    if (ids.isEmpty) return Stream.value(0);

    return Rx.combineLatestList(ids.map(getAccountSnapshots)).switchMap((
      snapshotsByAccount,
    ) {
      final contributions =
          <({double amount, String currencyId, DateTime date})>[];

      for (final accountSnapshots in snapshotsByAccount) {
        final snapshots = accountSnapshots.reversed.toList();

        for (var i = 1; i < snapshots.length; i++) {
          final current = snapshots[i];
          if (current.date.isBefore(minDate) || current.date.isAfter(maxDate)) {
            continue;
          }

          final previousCosts = {
            for (final position in snapshots[i - 1].positions)
              position.row.securityID: position.cost,
          };

          for (final position in current.positions) {
            final increase =
                position.cost - (previousCosts[position.row.securityID] ?? 0);
            if (increase <= 0) continue;

            contributions.add((
              amount: increase,
              currencyId: position.security.currencyId,
              date: current.date,
            ));
          }
        }
      }

      if (contributions.isEmpty) return Stream.value(0);
      if (!convertToPreferred) {
        return Stream.value(
          contributions.fold<double>(0, (sum, item) => sum + item.amount),
        );
      }

      return Rx.combineLatestList(
        contributions.map(
          (item) => ExchangeRateService.instance
              .calculateExchangeRateToPreferredCurrency(
                amount: item.amount,
                fromCurrency: item.currencyId,
                date: item.date,
              ),
        ),
      ).map((values) => values.fold<double>(0, (sum, value) => sum + value));
    });
  }

  /// The snapshot in effect at [date] (the most recent on or before it, defaults
  /// to now) with its positions, or `null` if the account has no snapshot yet.
  Stream<AccountSnapshotWithPositions?> getEffectiveSnapshot(
    String accountId, [
    DateTime? date,
  ]) {
    final effectiveDate = date ?? DateTime.now();

    return getAccountSnapshots(accountId).map((all) {
      for (final snapshot in all) {
        if (!snapshot.date.isAfter(effectiveDate)) return snapshot;
      }
      return null;
    });
  }

  /// Saves the portfolio and its holdings mirror together. Only an explicitly
  /// selected manual snapshot can be edited. A priced snapshot is a historical
  /// valuation, even when it was the source for the editor.
  ///
  /// [cash] is the account's cash balance on [date], in the account currency. A
  /// snapshot is the account's authoritative state on its date, so this value
  /// anchors the cash side of the balance from [date] on (see
  /// `AccountService.getAccountCash`). Pass the cash the account is currently
  /// believed to have if the intent is only to update the positions.
  ///
  Future<void> saveAccountSnapshot({
    required String accountId,
    required DateTime date,
    required List<({String securityId, double quantity, double avgCostPrice})>
    positions,
    required double cash,
    String? replaceSnapshotId,
    Map<String, SnapshotPrice>? valuations,
  }) async {
    if (!cash.isFinite ||
        positions.any(
          (p) => !p.quantity.isFinite || !p.avgCostPrice.isFinite,
        )) {
      throw const FormatException('Snapshot values must be finite');
    }

    final active = positions.where((p) => p.quantity > 0).toList();
    final bySecurity = {
      for (final p in active)
        p.securityId: (quantity: p.quantity, avgCostPrice: p.avgCostPrice),
    };
    if (bySecurity.length != active.length) {
      throw const FormatException('Duplicate security in snapshot');
    }

    await db.transaction(() async {
      final editingId = replaceSnapshotId == null || valuations != null
          ? null
          : await _editableSnapshotId(accountId, replaceSnapshotId);
      var collision = await _snapshotAt(accountId, date, editingId);
      if (editingId == null &&
          valuations == null &&
          collision?.cash == cash &&
          await _hasPrices(collision!.id) &&
          await _samePositions(collision.id, bySecurity)) {
        return;
      }

      // SQLite compares snapshot instants with millisecond precision.
      while (collision != null) {
        date = date.add(const Duration(milliseconds: 1));
        collision = await _snapshotAt(accountId, date, editingId);
      }
      final snapshotId = editingId ?? generateUUID();
      final header = AccountSnapshotInDB(
        id: snapshotId,
        accountID: accountId,
        date: date,
        cash: cash,
      );
      if (editingId != null) {
        await db.update(db.accountSnapshots).replace(header);
        await (db.delete(
          db.holdingSnapshots,
        )..where((p) => p.snapshotID.equals(snapshotId))).go();
      } else {
        await db.into(db.accountSnapshots).insert(header);
      }

      for (final p in active) {
        await db
            .into(db.holdingSnapshots)
            .insert(
              HoldingSnapshotInDB(
                id: generateUUID(),
                snapshotID: snapshotId,
                securityID: p.securityId,
                quantity: p.quantity,
                avgCostPrice: p.avgCostPrice,
              ),
            );

        if (valuations != null) {
          final quote = valuations[p.securityId]!;
          await db.customStatement(
            'INSERT INTO ferux_snapshot_prices '
            '(snapshot_id, security_id, price, rate, security_currency, account_currency) '
            'VALUES (?, ?, ?, ?, ?, ?)',
            [
              snapshotId,
              p.securityId,
              quote.price,
              quote.rate,
              quote.securityCurrency,
              quote.accountCurrency,
            ],
          );
        }
      }
      await syncHoldingsFromLatestSnapshot(accountId);
    });
  }

  Future<String?> _editableSnapshotId(String accountId, String id) async {
    final source =
        await (db.select(db.accountSnapshots)
              ..where((s) => s.accountID.equals(accountId) & s.id.equals(id)))
            .getSingleOrNull();
    if (source == null) throw const PortfolioChanged();
    return await _hasPrices(id) ? null : id;
  }

  Future<bool> _hasPrices(String id) async {
    final row = await db
        .customSelect(
          'SELECT EXISTS(SELECT 1 FROM ferux_snapshot_prices WHERE snapshot_id = ?) AS priced',
          variables: [Variable.withString(id)],
        )
        .getSingle();
    return row.read<bool>('priced');
  }

  Future<AccountSnapshotInDB?> _snapshotAt(
    String accountId,
    DateTime date,
    String? editingId,
  ) {
    final query = db.select(db.accountSnapshots)
      ..where(
        (s) =>
            s.accountID.equals(accountId) &
            s.date.julianday.equalsExp(Variable.withDateTime(date).julianday),
      )
      ..limit(1);
    if (editingId != null) query.where((s) => s.id.isNotValue(editingId));
    return query.getSingleOrNull();
  }

  Future<bool> _samePositions(
    String snapshotId,
    Map<String, ({double quantity, double avgCostPrice})> positions,
  ) async {
    final saved = await (db.select(
      db.holdingSnapshots,
    )..where((p) => p.snapshotID.equals(snapshotId))).get();
    return saved.length == positions.length &&
        saved.every(
          (p) =>
              positions[p.securityID] ==
              (quantity: p.quantity, avgCostPrice: p.avgCostPrice),
        );
  }

  Future<void> _deletePrices(String snapshotId) async {
    await db.customStatement(
      'DELETE FROM ferux_snapshot_prices WHERE snapshot_id = ?',
      [snapshotId],
    );
  }

  /// Removes a portfolio snapshot (its positions cascade) and rebuilds the
  /// account's current holdings from the remaining latest snapshot.
  Future<void> deleteAccountSnapshot(
    String snapshotId,
    String accountId,
  ) async {
    await db.transaction(() async {
      final deleted =
          await (db.delete(db.accountSnapshots)..where(
                (s) => s.accountID.equals(accountId) & s.id.equals(snapshotId),
              ))
              .go();
      if (deleted == 0) return;
      await _deletePrices(snapshotId);
      await db.customUpdate(
        'DELETE FROM ferux_settings WHERE key = ? AND value = ?',
        variables: [
          Variable.withString('$snapshotCashAnchorPrefix$snapshotId'),
          Variable.withString(accountId),
        ],
        updates: {db.accountSnapshots},
      );
      await syncHoldingsFromLatestSnapshot(accountId);
    });
  }

  /// Rebuilds the `holdings` rows of [accountId] from its most recent snapshot:
  /// upserts a holding per position and removes holdings for securities absent
  /// from that snapshot (or clears them all when there is no snapshot left).
  Future<void> syncHoldingsFromLatestSnapshot(String accountId) async {
    final latest =
        await (db.select(db.accountSnapshots)
              ..where((tbl) => tbl.accountID.equals(accountId))
              ..orderBy([
                (tbl) => OrderingTerm.desc(tbl.date.julianday),
                (tbl) => OrderingTerm.desc(tbl.date),
              ])
              ..limit(1))
            .getSingleOrNull();

    if (latest == null) {
      await (db.delete(
        db.holdings,
      )..where((h) => h.accountID.equals(accountId))).go();
      return;
    }

    final positions = await (db.select(
      db.holdingSnapshots,
    )..where((tbl) => tbl.snapshotID.equals(latest.id))).get();

    if (positions.isEmpty) {
      await (db.delete(
        db.holdings,
      )..where((h) => h.accountID.equals(accountId))).go();
      return;
    }

    final keepSecurityIds = positions.map((p) => p.securityID).toList();

    await (db.delete(db.holdings)..where(
          (h) =>
              h.accountID.equals(accountId) &
              h.securityID.isNotIn(keepSecurityIds),
        ))
        .go();

    for (final p in positions) {
      await setHolding(
        accountId: accountId,
        securityId: p.securityID,
        quantity: p.quantity,
        avgCostPrice: p.avgCostPrice,
      );
    }
  }

  /// Carries the current positions of [accountId] over to the data source that
  /// the [to] tracking mode reads from, so switching modes does not make the
  /// account's securities disappear from balances and charts.
  ///
  /// - to `holdings`: the positions become a portfolio snapshot dated [date]
  ///   (defaults to now), which is what holdings mode values them from. Pass
  ///   the account's cash balance at [date] as [snapshotCash] (see
  ///   `AccountService.getAccountCash`).
  /// - to `transactions`: every position that has no trade history in this
  ///   account gets an anchor buy of the units held at their average cost. The
  ///   trade moves no cash (the money already left the account when the
  ///   position was funded), so only the position is reconstructed. Positions
  ///   that do have trades are realigned with them, since that is what
  ///   transactions mode considers the truth. When the ledger has no cash
  ///   trades, the effective snapshot also anchors cash.
  ///
  /// Only the *current* positions are converted: valuations before [date] keep
  /// coming from whatever history the new source already holds.
  ///
  /// This does not change the account row itself; save the account with its new
  /// [AccountTrackingMode] as usual.
  Future<void> convertTrackingMode({
    required String accountId,
    required AccountTrackingMode to,
    DateTime? date,
    String? anchorTradeTitle,
    double snapshotCash = 0,
  }) => db.transaction(() async {
    final effectiveDate = date ?? _now();
    final positions = await _positionsAt(
      effectiveDate,
      accountId: accountId,
    ).map(_position).get();
    if (to == AccountTrackingMode.holdings) {
      // An empty snapshot supersedes earlier positions and clears stale holdings.
      await saveAccountSnapshot(
        accountId: accountId,
        date: effectiveDate,
        cash: snapshotCash,
        positions: [
          for (final p in positions)
            (
              securityId: p.securityID,
              quantity: p.quantity,
              avgCostPrice: p.avgCostPrice,
            ),
        ],
      );

      return;
    }

    await _carrySnapshotCash(accountId, effectiveDate);
    for (final p in positions) {
      final replayed = await _replayTrades(accountId, p.securityID);

      if (replayed.quantity <= 0) {
        await _recordTrade(
          accountId: accountId,
          securityId: p.securityID,
          quantity: p.quantity,
          pricePerUnit: p.avgCostPrice,
          cashDelta: 0,
          date: effectiveDate,
          title: anchorTradeTitle,
        );
      }

      await recomputeHolding(accountId: accountId, securityId: p.securityID);
    }
  });

  Future<void> _carrySnapshotCash(String accountId, DateTime date) async {
    // Keep an earlier anchor when the user has since recorded real trades.
    // Their cash movements belong to the ledger. Zero-cash opening positions
    // and pending, voided or future trades do not take over the cash balance.
    await db.customUpdate(
      '''
      INSERT OR IGNORE INTO ferux_settings (key, value)
      SELECT '$snapshotCashAnchorPrefix' || s.id, s.accountID FROM accountSnapshots s
      WHERE s.id = (${latestSnapshotIdSql('?1', '?2')})
        AND NOT EXISTS (
          SELECT 1 FROM transactions t
          WHERE t.accountID = ?1 AND $_postedTradeSql
            AND t.value <> 0
            AND julianday(t.date) <= julianday(?2)
        )
      ''',
      variables: [Variable.withString(accountId), Variable.withDateTime(date)],
      updates: {db.accountSnapshots},
    );
  }

  /// Inserts the cash leg of a trade. Goes through [db] (and not
  /// [TransactionService]) so it takes part in the caller's transaction.
  Future<void> _recordTrade({
    required String accountId,
    required String securityId,
    required double quantity,
    required double pricePerUnit,
    required double cashDelta,
    required DateTime date,
    String? title,
    String? notes,
  }) async {
    validateTradeDate(date);

    await db
        .into(db.transactions)
        .insert(
          TransactionInDB(
            id: generateUUID(),
            date: date,
            accountID: accountId,
            value: cashDelta,
            type: TransactionType.investment,
            securityID: securityId,
            quantity: quantity,
            pricePerUnit: pricePerUnit,
            isHidden: false,
            title: title,
            notes: notes,
          ),
        );

    db.markTablesUpdated([db.accounts]);
  }
}
