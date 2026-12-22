import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/market_data/moex_provider.dart';

void main() {
  test('searches names, ticker and ISIN in the cached board and ranks prefixes first', () async {
    var requests = 0;
    final provider = MoexProvider(
      client: MockClient((request) async {
        requests++;
        expect(request.url.host, 'iss.moex.com');
        expect(request.url.path, '$_boardPath/securities.json');
        expect(request.followRedirects, isFalse);
        expect(request.url.queryParameters, {
          'iss.meta': 'off',
          'iss.only': 'securities',
          'securities.columns': _catalogColumns.join(','),
        });

        return _catalogResponse();
      }),
    );

    final result = (await provider.search('sber.me')).single;
    expect(result.symbol, 'SBER.ME');
    expect(result.name, 'Сбербанк России');
    expect(result.quoteType, 'EQUITY');
    expect(result.exchange, 'MISX');
    expect(result.exchangeName, 'MOEX');
    expect(result.currencyCode, 'RUB');
    expect(provider.logoUrl(result.symbol), isNull);

    expect((await provider.search('SBER')).single.symbol, 'SBER.ME');
    expect((await provider.search('RU0009029540')).single.symbol, 'SBER.ME');
    expect((await provider.search('sberbank')).single.symbol, 'SBER.ME');
    expect((await provider.search('сбербанк')).single.symbol, 'SBER.ME');
    expect((await provider.search('елка')).single.symbol, 'TREE.ME');
    expect((await provider.search('росси', limit: 1)).single.symbol, 'TREE.ME');
    expect((await provider.search('tree')).single.quoteType, 'ETF');
    expect(await provider.search('unsupported'), isEmpty);
    expect(await provider.search('sber', limit: 0), isEmpty);
    expect(requests, 1);
  });

  test(
    'shares an in-flight catalog request and retries after a failure',
    () async {
      var requests = 0;
      final pending = Completer<http.Response>();
      final provider = MoexProvider(
        client: MockClient((_) async {
          if (++requests == 1) return pending.future;
          return _catalogResponse();
        }),
      );

      final first = provider.search('sber');
      final second = provider.search('tree');
      pending.complete(
        http.Response('', 302, headers: {'location': 'https://example.com/'}),
      );
      expect(await first, isEmpty);
      expect(await second, isEmpty);
      expect(requests, 1);

      expect((await provider.search('sber')).single.symbol, 'SBER.ME');
      expect(requests, 2);
    },
  );

  test(
    'fetches a canonical MOEX symbol and prefers the recent last price',
    () async {
      var requests = 0;
      final provider = MoexProvider(
        now: _now,
        client: MockClient((request) async {
          requests++;
          expect(request.url.host, 'iss.moex.com');
          expect(request.url.path, '$_boardPath/securities/SBER.json');
          expect(request.followRedirects, isFalse);
          expect(request.url.queryParameters, {
            'iss.meta': 'off',
            'iss.only': 'securities,marketdata',
            'securities.columns': _quoteColumns.join(','),
            'marketdata.columns': _marketColumns.join(','),
          });

          return _quoteResponse();
        }),
      );

      expect(await provider.getQuote('SBER'), isNull);
      expect(await provider.getQuote('../SBER.ME'), isNull);
      final quote = (await provider.getQuote('sber.me'))!;
      expect(quote.symbol, 'SBER.ME');
      expect(quote.currencyCode, 'RUB');
      expect(quote.price, 271.35);
      expect(requests, 1);
    },
  );

  test('falls back to the current or previous price when the latest is unavailable', () async {
    final cases = <(http.Response, double?)>[
      (_quoteResponse(last: 0), 270.11),
      (_quoteResponse(last: 'invalid', current: -1), 270.04),
      (_quoteResponse(marketTime: '2026-12-01 19:15:15'), 270.04),
      (_quoteResponse(marketTime: '19:15:15'), 270.04),
      (_quoteResponse(marketTime: '2026-12-20 21:15:15'), 270.04),
      (_quoteResponse(marketBoard: 'OTHER'), 270.04),
      (_quoteResponse(securityId: 'OTHER'), null),
      (_quoteResponse(securityBoard: 'OTHER'), null),
      (_quoteResponse(last: 0, current: 0, previousDate: '2026-12-06'), 270.04),
      (_quoteResponse(last: 0, current: 0, previousDate: '2026-12-05'), null),
      (_quoteResponse(last: 0, current: 0, previousDate: '2026-11-31'), null),
      (_quoteResponse(last: 0, current: 0, previous: -1), null),
    ];
    for (final (response, expected) in cases) {
      final provider = MoexProvider(
        now: _now,
        client: MockClient((_) async => response),
      );
      expect(
        (await provider.getQuote('SBER.ME'))?.price,
        expected,
        reason: response.body,
      );
    }
  });

  test('binds ISS rows to returned columns and skips malformed rows', () async {
    final provider = MoexProvider(
      now: _now,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/securities.json')) {
          return _jsonResponse({
            'securities': {
              'columns': ['EXTRA', ..._catalogColumns.reversed],
              'data': [
                42,
                ['wrong length'],
                [null, '1', 'SUR', null, 'Sber', false, 'Сбер', 'TQBR', 'SBER'],
              ],
            },
          });
        }

        return _jsonResponse({
          'securities': {
            'columns': _quoteColumns.reversed.toList(),
            'data': [
              [],
              ['SUR', '2026-12-18', 270.04, 'TQBR', 'SBER'],
            ],
          },
          'marketdata': {
            'columns': _marketColumns.reversed.toList(),
            'data': [
              ['2026-12-20 19:15:15', 270.11, 'invalid', 'TQBR', 'SBER'],
            ],
          },
        });
      }),
    );

    final result = (await provider.search('sber')).single;
    expect(result.name, 'Сбер');
    expect(result.currencyCode, 'RUB');
    expect((await provider.getQuote(result.symbol))?.price, 270.11);
  });

  test('degrades gracefully when the network or response fails', () async {
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/securities.json')) {
        throw TimeoutException('ISS unavailable');
      }
      return http.Response('<html>', 200);
    });
    final provider = MoexProvider(client: client);

    expect(await provider.search('sber'), isEmpty);
    expect(await provider.getQuote('SBER.ME'), isNull);
  });
}

const _boardPath = '/iss/engines/stock/markets/shares/boards/TQBR';
const _catalogColumns = [
  'SECID',
  'BOARDID',
  'SHORTNAME',
  'SECNAME',
  'LATNAME',
  'ISIN',
  'CURRENCYID',
  'SECTYPE',
];
const _quoteColumns = [
  'SECID',
  'BOARDID',
  'PREVPRICE',
  'PREVDATE',
  'CURRENCYID',
];
const _marketColumns = ['SECID', 'BOARDID', 'LAST', 'LCURRENTPRICE', 'SYSTIME'];

DateTime _now() => DateTime.utc(2026, 12, 20, 17);

http.Response _catalogResponse() => _jsonResponse({
  'securities': {
    'columns': _catalogColumns,
    'data': [
      [
        'SBER',
        'TQBR',
        'Сбербанк',
        'Сбербанк России',
        'Sberbank',
        'RU0009029540',
        'SUR',
        '1',
      ],
      [
        'TREE',
        'TQBR',
        'Ёлка ETF',
        'Российские активы',
        'Tree Fund',
        'RU0000000001',
        'SUR',
        'J',
      ],
      [
        'IG',
        'TQBR',
        'Unsupported',
        'Unsupported',
        'Unsupported',
        null,
        'SUR',
        'B',
      ],
      [
        'ELSE',
        'OTHER',
        'Unsupported',
        'Unsupported',
        'Unsupported',
        null,
        'SUR',
        'D',
      ],
    ],
  },
});

http.Response _quoteResponse({
  String securityId = 'SBER',
  String securityBoard = 'TQBR',
  String marketBoard = 'TQBR',
  Object? last = 271.35,
  Object? current = 270.11,
  Object? previous = 270.04,
  String marketTime = '2026-12-20 19:15:15',
  String previousDate = '2026-12-18',
}) => _jsonResponse({
  'securities': {
    'columns': _quoteColumns,
    'data': [
      [securityId, securityBoard, previous, previousDate, 'SUR'],
    ],
  },
  'marketdata': {
    'columns': _marketColumns,
    'data': [
      ['SBER', marketBoard, last, current, marketTime],
    ],
  },
});

http.Response _jsonResponse(Map<String, Object?> data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
