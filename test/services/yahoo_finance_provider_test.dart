import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/market_data/yahoo_finance_provider.dart';

void main() {
  final now = DateTime.utc(2026, 12, 16, 12);
  final nowSeconds = now.millisecondsSinceEpoch ~/ 1000;

  test(
    'search decodes UTF-8 and limits usable results after malformed rows',
    () async {
      final requests = <Uri>[];
      final provider = YahooFinanceProvider(
        client: MockClient((request) async {
          requests.add(request.url);
          return _json({
            'quotes': [
              42,
              {'symbol': false, 'quoteType': 'EQUITY'},
              {
                'symbol': 'BAD',
                'quoteType': ['EQUITY'],
              },
              {'symbol': 'INDEX', 'quoteType': 'INDEX'},
              {
                'symbol': '6758.T',
                'quoteType': 'EQUITY',
                'longname': '架空エレクトロニクス',
                'exchange': 'JPX',
                'exchDisp': 'Tokyo',
                'currency': 'JPY',
                'sector': ['wrong shape'],
              },
              {
                'symbol': 'EXAMPLE.DE',
                'quoteType': 'ETF',
                'longname': ['wrong shape'],
                'shortname': 'Beispiel für Europa',
                'exchange': 'GER',
                'exchDisp': 42,
                'industry': 'Financial Services',
              },
              {'symbol': 'EXTRA', 'quoteType': 'EQUITY'},
            ],
          });
        }),
      );

      final results = await provider.search(' 株式 ', limit: 2);

      expect(requests.single.path, '/v1/finance/search');
      expect(requests.single.queryParameters['q'], '株式');
      expect(requests.single.queryParameters['quotesCount'], '2');
      expect(results.map((result) => result.symbol), ['6758.T', 'EXAMPLE.DE']);
      expect(results.first.name, '架空エレクトロニクス');
      expect(results.first.exchange, 'JPX');
      expect(results.first.exchangeName, 'Tokyo');
      expect(results.first.currencyCode, 'JPY');
      expect(results.first.sector, isNull);
      expect(results.last.name, 'Beispiel für Europa');
      expect(results.last.exchangeName, isNull);
      expect(results.last.industry, 'Financial Services');
    },
  );

  test(
    'does not request blank symbols, blank searches, or unusable limits',
    () async {
      var requests = 0;
      final provider = YahooFinanceProvider(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 404);
        }),
      );

      expect(await provider.search(' '), isEmpty);
      expect(await provider.search('ETFs', limit: 0), isEmpty);
      expect(await provider.search('ETFs', limit: -1), isEmpty);
      expect(await provider.lookupSymbol(' '), isNull);
      expect(await provider.getQuote(' '), isNull);
      expect(requests, 0);
    },
  );

  test(
    'exact lookup accepts the canonical chart symbol regardless of case',
    () async {
      final uris = <Uri>[];
      final provider = YahooFinanceProvider(
        client: MockClient((request) async {
          uris.add(request.url);
          return _chart({
            'symbol': '6758.T',
            'instrumentType': 'EQUITY',
            'shortName': '架空エレクトロニクス',
            'exchangeName': 'JPX',
            'fullExchangeName': 'Tokyo',
            'currency': 'JPY',
          });
        }),
      );

      final result = await provider.lookupSymbol(' 6758.t ');

      expect(uris.single.path, '/v8/finance/chart/6758.t');
      expect(uris.single.queryParameters, {'range': '1d', 'interval': '1d'});
      expect(result?.symbol, '6758.T');
      expect(result?.name, '架空エレクトロニクス');
      expect(result?.quoteType, 'EQUITY');
      expect(result?.exchange, 'JPX');
      expect(result?.exchangeName, 'Tokyo');
      expect(result?.currencyCode, 'JPY');
    },
  );

  test(
    'exact lookup rejects mismatched symbols and unsupported instruments',
    () async {
      for (final fields in [
        {'symbol': 'EXAMPLE', 'instrumentType': 'EQUITY'},
        {'symbol': 'EXAMPLE.L', 'instrumentType': 'INDEX'},
        {'symbol': 'EXAMPLE.L', 'instrumentType': 42},
      ]) {
        final provider = YahooFinanceProvider(
          client: MockClient((_) async => _chart(fields)),
        );

        expect(
          await provider.lookupSymbol('EXAMPLE.L'),
          isNull,
          reason: '$fields',
        );
      }
    },
  );

  test('exact lookup normalizes a London pence currency hint', () async {
    final provider = YahooFinanceProvider(
      client: MockClient(
        (_) async => _chart({
          'symbol': 'EXAMPLE.L',
          'instrumentType': 'ETF',
          'longName': 'Example London Fund',
          'shortName': 'Example Fund',
          'currency': 'GBp',
        }),
      ),
    );

    final result = await provider.lookupSymbol('EXAMPLE.L');

    expect(result?.name, 'Example London Fund');
    expect(result?.currencyCode, 'GBP');
  });

  test('converts only pence prices to pounds in London quotes', () async {
    for (final (currency, price, code, expectedPrice) in [
      ('GBp', 698.05, 'GBP', 6.9805),
      ('GBX', 698.05, 'GBP', 6.9805),
      ('GBX', 1e21, 'GBP', 1e19),
      ('GBP', 698.05, 'GBP', 698.05),
      ('JPY', 4250, 'JPY', 4250.0),
    ]) {
      final ticker = currency == 'JPY' ? '6758.T' : 'EXAMPLE.L';
      final provider = YahooFinanceProvider(
        now: () => now,
        client: MockClient(
          (_) async => _chart({
            'symbol': ticker,
            'currency': currency,
            'regularMarketPrice': price,
            'regularMarketTime':
                nowSeconds - const Duration(days: 14).inSeconds,
          }),
        ),
      );

      final quote = await provider.getQuote(ticker.toLowerCase());

      expect(quote?.currencyCode, code, reason: currency);
      expect(quote?.price, expectedPrice, reason: currency);
    }
  });

  test(
    'rejects unusable quote prices, stale timestamps, and wrong listings',
    () async {
      for (final fields in [
        {'symbol': 'EXAMPLE'},
        {'currency': null},
        {'currency': ' '},
        {'currency': 42},
        {'regularMarketTime': null},
        {'regularMarketTime': '$nowSeconds'},
        {'regularMarketTime': nowSeconds * 1000},
        {'regularMarketTime': nowSeconds + 1},
        {
          'regularMarketTime':
              nowSeconds - const Duration(days: 14).inSeconds - 1,
        },
        {'regularMarketPrice': null},
        {'regularMarketPrice': '25.50'},
        {'regularMarketPrice': 0},
        {'regularMarketPrice': -5.0},
      ]) {
        final provider = YahooFinanceProvider(
          now: () => now,
          client: MockClient(
            (_) async => _chart({
              'symbol': 'EXAMPLE.DE',
              'currency': 'EUR',
              'regularMarketPrice': 25.50,
              'regularMarketTime': nowSeconds,
              ...fields,
            }),
          ),
        );

        expect(
          await provider.getQuote('EXAMPLE.DE'),
          isNull,
          reason: '$fields',
        );
      }
    },
  );

  test('rejects prices outside the finite double range', () async {
    final provider = YahooFinanceProvider(
      now: () => now,
      client: MockClient(
        (_) async => http.Response(
          '{"chart":{"result":[{"meta":{"symbol":"EXAMPLE","currency":"USD",'
          '"regularMarketTime":$nowSeconds,"regularMarketPrice":1e999}}]}}',
          200,
        ),
      ),
    );

    expect(await provider.getQuote('EXAMPLE'), isNull);
  });

  test('HTTP and decoding failures return no market data', () async {
    for (final response in <http.Response Function()>[
      () => throw http.ClientException('offline'),
      () => http.Response('', 429),
      () => http.Response('<html>', 200),
      () => _json(['unexpected root']),
      () => _json({
        'quotes': 42,
        'chart': {
          'result': [42],
        },
      }),
    ]) {
      final provider = YahooFinanceProvider(
        client: MockClient((_) async => response()),
      );

      expect(await provider.search('EXAMPLE'), isEmpty);
      expect(await provider.lookupSymbol('EXAMPLE'), isNull);
      expect(await provider.getQuote('EXAMPLE'), isNull);
    }
  });
}

http.Response _json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

http.Response _chart(Map<String, Object?> meta) => _json({
  'chart': {
    'result': [
      {'meta': meta},
    ],
    'error': null,
  },
});
