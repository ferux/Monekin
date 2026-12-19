import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/exchange-rate/currency_api_client.dart';

void main() {
  final day = DateTime(2026, 3, 5, 23, 58);
  const snapshot =
      '{"date":"2026-03-05","usd":{"usd":1,"rub":80,"amd":400,"eur":0.8}}';

  test('uses the requested calendar day and computes direct, inverse and cross rates', () async {
    final api = CurrencyApiClient(
      client: MockClient((request) async {
        expect(
          request.url.toString(),
          'https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@2026-03-05/v1/currencies/usd.min.json',
        );
        return http.Response(snapshot, 200);
      }),
    );
    addTearDown(api.close);

    final table = (await api.fetch(day))!;
    expect(table.rate(from: 'USD', to: 'rub'), 80);
    expect(table.rate(from: 'RUB', to: 'USD'), 0.0125);
    expect(table.rate(from: ' AMD ', to: 'RUB'), 0.2);
    expect(table.rate(from: 'EUR', to: 'RUB'), 100);
    expect(table.rate(from: 'RUB', to: 'unknown'), isNull);
  });

  for (final (label, first) in <(String, http.Response Function())>[
    ('offline', () => throw const SocketException('offline')),
    ('timeout', () => throw TimeoutException('timeout')),
    ('rate limit', () => http.Response('', 429)),
    ('unavailable', () => http.Response('', 404)),
    ('invalid payload', () => http.Response('<html>', 200)),
    (
      'wrong date',
      () => http.Response(snapshot.replaceFirst('03-05', '03-04'), 200),
    ),
    (
      'invalid base',
      () => http.Response(snapshot.replaceFirst('"usd":1', '"usd":2'), 200),
    ),
  ]) {
    test('tries the second mirror on $label', () async {
      final requests = <Uri>[];
      final api = CurrencyApiClient(
        client: MockClient((request) async {
          requests.add(request.url);
          if (requests.length == 1) return first();
          return http.Response(snapshot, 200);
        }),
      );
      addTearDown(api.close);

      expect((await api.fetch(day))?.rate(from: 'AMD', to: 'RUB'), 0.2);
      expect(requests, hasLength(2));
      expect(
        requests.last.toString(),
        'https://2026-03-05.currency-api.pages.dev/v1/currencies/usd.min.json',
      );
    });
  }

  test('an unavailable archive day gives no suggestion', () async {
    final api = CurrencyApiClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    addTearDown(api.close);
    expect(await api.fetch(day), isNull);
  });

  test('rejects invalid numbers and retains valid rates from the table', () {
    final table = DailyRates.parse(
      '{"date":"2026-03-05","usd":{"usd":1,"rub":80,"eur":0,"amd":-1,"xyz":1e999}}',
      '2026-03-05',
    );
    expect(table.rate(from: 'USD', to: 'RUB'), 80);
    for (final code in ['EUR', 'AMD', 'XYZ']) {
      expect(table.rate(from: code, to: 'RUB'), isNull);
    }
  });
}
