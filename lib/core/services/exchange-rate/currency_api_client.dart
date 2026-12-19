import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:monekin/core/database/utils/converters/date_converters.dart';

const currencyApiCredit = 'Currency API · fawazahmed0';

/// One daily USD table covers every pair without sending the user's currencies.
class CurrencyApiClient {
  CurrencyApiClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  void close() => _client.close();

  /// Both mirrors publish dated snapshots. Reject mismatched dates so a stale
  /// response cannot fill a different day's history.
  Future<DailyRates?> fetch(DateTime date) async {
    final day = const DateTypeConverter().toSql(date);
    final mirrors = [
      Uri.https(
        'cdn.jsdelivr.net',
        '/npm/@fawazahmed0/currency-api@$day/v1/currencies/usd.min.json',
      ),
      Uri.https('$day.currency-api.pages.dev', '/v1/currencies/usd.min.json'),
    ];

    Exception? failure;
    for (final url in mirrors) {
      try {
        final response = await _client
            .get(url)
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 404) continue;
        if (response.statusCode != 200) {
          throw http.ClientException('HTTP ${response.statusCode}', url);
        }

        return DailyRates.parse(response.body, day);
      } on Exception catch (error) {
        failure = error;
      }
    }

    if (failure != null) throw failure;
    return null;
  }
}

class DailyRates {
  const DailyRates._(this._perDollar);

  final Map<String, double> _perDollar;

  factory DailyRates.parse(String body, String day) {
    final data = jsonDecode(body);
    if (data is! Map<String, dynamic> || data['date'] != day) {
      throw const FormatException('Unexpected exchange rate date');
    }

    final rates = data['usd'];
    if (rates is! Map<String, dynamic> || rates['usd'] != 1) {
      throw const FormatException('Invalid USD rate table');
    }

    final values = <String, double>{};
    for (final entry in rates.entries) {
      final rate = entry.value;
      if (rate is num && rate.isFinite && rate > 0) {
        values[entry.key] = rate.toDouble();
      }
    }
    if (values.length < 2) throw const FormatException('Empty rate table');
    return DailyRates._(values);
  }

  /// Amount of [to] received per one unit of [from].
  double? rate({required String from, required String to}) {
    final source = _perDollar[from.trim().toLowerCase()];
    final target = _perDollar[to.trim().toLowerCase()];
    if (source == null || target == null) return null;

    final value = target / source;
    return value.isFinite && value > 0 ? value : null;
  }
}
