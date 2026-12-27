part of 'holding_service.dart';

class MissingPortfolioPrices implements Exception {
  const MissingPortfolioPrices(this.instruments);
  final List<String> instruments;
}

class PortfolioChanged implements Exception {
  const PortfolioChanged();
}

class SnapshotCurrencyMismatch implements Exception {
  const SnapshotCurrencyMismatch();
}

extension PortfolioRefresh on HoldingService {
  /// Only public symbols leave the device. Fetch before opening the transaction.
  Future<void> refreshPortfolio(
    String accountId, {
    Future<MarketQuote?> Function(String)? fetchQuote,
    DateTime Function()? clock,
  }) async {
    final now = clock ?? DateTime.now;
    final source = await getEffectiveSnapshot(accountId, now()).first;
    if (source == null || source.isEmpty) throw const PortfolioChanged();

    final lookup = fetchQuote ?? MarketDataService.instance.getQuote;
    final quotes = <String, double>{};
    final failed = <String>[];
    for (final batch in source.positions.slices(4)) {
      await Future.wait(
        batch.map((position) async {
          final security = position.security;
          final symbol = security.ticker?.trim().toUpperCase() ?? '';
          final quote = symbol.isEmpty
              ? null
              : await _requestQuote(lookup, symbol);
          final price = quote?.price;
          if (quote?.symbol.toUpperCase() != symbol ||
              quote?.currencyCode != security.currencyId ||
              price == null ||
              !price.isFinite ||
              price <= 0) {
            failed.add(security.name);
            return;
          }

          quotes[security.id] = price;
        }),
      );
    }
    if (failed.isNotEmpty) throw MissingPortfolioPrices(failed);

    await db.transaction(() async {
      final date = now();
      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      final current = await getEffectiveSnapshot(accountId, date).first;
      if (account == null ||
          account.trackingMode != AccountTrackingMode.holdings ||
          current == null ||
          !_unchanged(source, current) ||
          !date.isAfter(current.date)) {
        throw const PortfolioChanged();
      }

      // Older versions allowed changing the account currency under a snapshot.
      final sourceCurrency = current.positions.first.valuation?.accountCurrency;
      if (sourceCurrency != null && sourceCurrency != account.currencyId) {
        throw const SnapshotCurrencyMismatch();
      }

      final prices = <String, SnapshotPrice>{};
      for (final position in current.positions) {
        final security = position.security;
        final rate = await _exchangeRates.findExchangeRate(
          fromCurrency: security.currencyId,
          toCurrency: account.currencyId,
          date: date,
        );
        if (rate == null) {
          failed.add(security.name);
          continue;
        }
        prices[security.id] = (
          price: quotes[security.id]!,
          rate: rate,
          securityCurrency: security.currencyId,
          accountCurrency: account.currencyId,
          inferred: false,
        );
      }
      if (failed.isNotEmpty) throw MissingPortfolioPrices(failed);

      final cash = await _cashAt(current, date);
      for (final item in prices.entries) {
        await _securities.updatePrice(item.key, item.value.price, date: date);
      }

      await saveAccountSnapshot(
        accountId: accountId,
        date: date,
        cash: cash,
        valuations: prices,
        positions: [
          for (final p in current.positions)
            (
              securityId: p.security.id,
              quantity: p.quantity,
              avgCostPrice: p.avgCostPrice,
            ),
        ],
      );
    });
  }

  Future<MarketQuote?> _requestQuote(
    Future<MarketQuote?> Function(String) lookup,
    String symbol,
  ) async {
    try {
      return await lookup(symbol);
    } on Exception {
      return null;
    }
  }

  bool _unchanged(
    AccountSnapshotWithPositions source,
    AccountSnapshotWithPositions current,
  ) {
    if (source.snapshot != current.snapshot ||
        source.positionsCount != current.positionsCount) {
      return false;
    }

    final before = {for (final p in source.positions) p.security.id: p};
    return current.positions.every((p) {
      final original = before[p.security.id];
      return original != null &&
          original.row == p.row &&
          original.security == p.security;
    });
  }

  /// The previous cash anchor already includes every posting through its
  /// timestamp. Carry forward only subsequent, posted ledger movements.
  Future<double> _cashAt(
    AccountSnapshotWithPositions source,
    DateTime date,
  ) async {
    final id = source.snapshot.accountID;
    final movements = await db
        .customSelect(
          snapshotMovementsSql(account: '?1', after: '?2', through: '?3'),
          variables: [
            Variable.withString(id),
            Variable.withDateTime(source.date),
            Variable.withDateTime(date),
          ],
        )
        .getSingle();
    return source.cash + movements.read<double>('delta');
  }
}
