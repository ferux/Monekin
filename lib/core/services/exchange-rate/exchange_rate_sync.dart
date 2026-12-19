import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/models/exchange-rate/exchange_rate.dart';
import 'package:monekin/core/services/exchange-rate/currency_api_client.dart';
import 'package:monekin/core/utils/uuid.dart';

class RateSyncResult {
  const RateSyncResult({
    required this.addedRates,
    required this.unavailableCurrencies,
    required this.connectionFailed,
  });

  final int addedRates;

  /// Currencies missing from the requested day's table.
  final List<String> unavailableCurrencies;

  /// Whether any request failed for network reasons (offline, timeout...).
  final bool connectionFailed;
}

/// Fetch one snapshot for the tracked currencies still missing a rate today.
Future<RateSyncResult> syncExchangeRates({
  required String preferredCurrency,
  CurrencyApiClient? client,
  ExchangeRateService? exchangeRates,
  DateTime? now,
}) async {
  final service = exchangeRates ?? ExchangeRateService.instance;
  final lastRates = await service.getExchangeRates().first;
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final missing = lastRates
      .where((last) => !DateUtils.isSameDay(last.date, today))
      .toList();
  if (missing.isEmpty) {
    return const RateSyncResult(
      addedRates: 0,
      unavailableCurrencies: [],
      connectionFailed: false,
    );
  }

  final api = client ?? CurrencyApiClient();
  final DailyRates? table;
  try {
    table = await api.fetch(today);
  } on Exception {
    return const RateSyncResult(
      addedRates: 0,
      unavailableCurrencies: [],
      connectionFailed: true,
    );
  } finally {
    if (client == null) api.close();
  }

  var added = 0;
  final unavailable = <String>[];
  for (final last in missing) {
    final rate = table?.rate(from: last.currencyCode, to: preferredCurrency);
    if (rate == null) {
      unavailable.add(last.currencyCode);
      continue;
    }

    final inserted = await service.insertExchangeRateIfMissing(
      ExchangeRate(
        id: generateUUID(),
        currency: last.currency,
        date: today,
        exchangeRate: rate,
      ),
      expectedBaseCurrency: preferredCurrency,
    );
    if (inserted) added++;
  }

  return RateSyncResult(
    addedRates: added,
    unavailableCurrencies: unavailable,
    connectionFailed: false,
  );
}
