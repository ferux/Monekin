import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/market_data/market_data_service.dart';
import 'package:monekin/core/services/market_data/moex_client.dart';
import 'package:monekin/core/services/market_data/moex_provider.dart';
import 'package:monekin/core/services/market_data/stock_exchange.enum.dart';
import 'package:monekin/core/services/market_data/yahoo_finance_provider.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  test(
    'each exchange has a label and scoped tickers keep their venue',
    () async {
      final t = await AppLocale.en.build();
      for (final exchange in StockExchange.values) {
        expect(t.ferux_markets.venues[exchange.name.toLowerCase()], isNotEmpty);
      }
      expect(StockExchange.hongKong.tickerFor('700'), '0700.HK');
      expect(StockExchange.korea.tickerFor('5930'), '005930.KS');
      expect(StockExchange.xetra.tickerFor('sap.de'), 'SAP.DE');
      expect(StockExchange.xetra.tickerFor('sap.l'), isNull);
      expect(StockExchange.nyse.tickerFor('BRK.B'), 'BRK-B');
    },
  );

  test(
    'the MOEX TLS client only accepts the HTTPS origin for ISS',
    () async {
      final client = MoexClient();
      addTearDown(client.close);
      for (final url in [
        'http://iss.moex.com/iss/securities.json',
        'https://iss.moex.com.example.org/iss/securities.json',
        'https://iss.moex.com:444/iss/securities.json',
        'https://example.org/iss/securities.json',
      ]) {
        await expectLater(
          client.get(Uri.parse(url)),
          throwsA(isA<http.ClientException>()),
        );
      }
    },
  );

  test(
    'a local listing missing among US suggestions is verified by symbol',
    () async {
      final requests = <Uri>[];
      final service = MarketDataService(
        YahooFinanceProvider(
          client: MockClient((req) async {
            requests.add(req.url);
            if (req.url.path.endsWith('/search')) {
              return _json({
                'quotes': [_hit('DUAL', 'NYQ')],
              });
            }
            return _json({
              'chart': {
                'result': [
                  {
                    'meta': {
                      'symbol': 'DUAL.DE',
                      'exchangeName': 'GER',
                      'instrumentType': 'EQUITY',
                      'currency': 'EUR',
                    },
                  },
                ],
              },
            });
          }),
        ),
        MoexProvider(
          client: MockClient(
            (_) => throw StateError('unexpected MOEX request'),
          ),
        ),
      );

      final results = await service
          .search('DUAL', exchange: StockExchange.xetra)
          .last;
      expect(results.single.symbol, 'DUAL.DE');
      expect(results.single.currencyCode, 'EUR');
      expect(requests.last.path, endsWith('/chart/DUAL.DE'));
    },
  );

  test(
    'results arrive independently and keep distinct cross-listings',
    () async {
      final delayed = Completer<http.Response>();
      final service = MarketDataService(
        YahooFinanceProvider(
          client: MockClient(
            (_) async => _json({
              'quotes': [
                _hit('DUAL', 'NMS'),
                _hit('DUAL.DE', 'GER'),
                _hit('DUAL', 'NMS'),
                _hit('DUAL.ME', 'MCX'),
              ],
            }),
          ),
        ),
        MoexProvider(client: MockClient((_) => delayed.future)),
      );

      final batches = StreamIterator(service.search('DUAL'));
      expect(await batches.moveNext(), isTrue);
      expect(batches.current.map((r) => r.symbol), ['DUAL', 'DUAL.DE']);
      delayed.complete(_catalog());
      expect(await batches.moveNext(), isTrue);
      expect(batches.current.map((r) => r.symbol), [
        'DUAL',
        'DUAL.DE',
        'DUAL.ME',
      ]);
      expect(batches.current.last.exchange, 'MISX');
      expect(await batches.moveNext(), isFalse);
    },
  );

  test(
    'MOEX only uses ISS and does not fall back to stale Yahoo quotes',
    () async {
      var calls = 0;
      final service = MarketDataService(
        YahooFinanceProvider(
          client: MockClient((_) async {
            calls++;
            return _json({'quotes': []});
          }),
        ),
        MoexProvider(
          client: MockClient(
            (r) async => r.url.path.endsWith('/securities.json')
                ? _catalog()
                : http.Response('', 503),
          ),
        ),
      );
      for (final query in ['Тест', 'dual.me']) {
        final result = (await service.search(query).last).single;
        expect(result.symbol, 'DUAL.ME');
        expect(
          MarketDataService.classificationFor(result).map((g) => g.categoryId),
          contains('r_eu_east'),
        );
        expect(service.logoUrlForTicker(result.symbol), isNull);
        expect(await service.getQuote(result.symbol), isNull);
      }
      expect(calls, 0);
    },
  );
}

Map<String, String> _hit(String symbol, String code) => {
  'symbol': symbol,
  'quoteType': 'EQUITY',
  'exchange': code,
};

http.Response _json(Map<String, Object?> data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

http.Response _catalog() => _json({
  'securities': {
    'columns': [
      'SECID',
      'BOARDID',
      'SHORTNAME',
      'SECNAME',
      'LATNAME',
      'ISIN',
      'CURRENCYID',
      'SECTYPE',
    ],
    'data': [
      ['DUAL', 'TQBR', 'Тест', 'Тест АО', 'Test', null, 'SUR', '1'],
    ],
  },
});
