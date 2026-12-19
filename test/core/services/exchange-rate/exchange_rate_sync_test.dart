import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/services/exchange-rate/exchange_rate_sync.dart';
import 'package:monekin/core/services/exchange-rate/currency_api_client.dart';

void main() {
  late AppDB db;
  late ExchangeRateService service;
  late Map<SettingKey, String?> previousSettings;
  final today = DateTime(2026, 10, 29);

  Future<void> save(String id, String currency, DateTime date, double rate) {
    return db
        .into(db.exchangeRates)
        .insert(
          ExchangeRateInDB(
            id: id,
            date: date,
            currencyCode: currency,
            exchangeRate: rate,
          ),
        );
  }

  Future<RateSyncResult> sync(
    Future<http.Response> Function(http.Request) handle,
  ) {
    return syncExchangeRates(
      preferredCurrency: 'EUR',
      client: CurrencyApiClient(client: MockClient(handle)),
      exchangeRates: service,
      now: today,
    );
  }

  http.Response quote() => http.Response(
    '{"date":"2026-10-29","usd":{"usd":1,"eur":1.2,"gbp":0.8}}',
    200,
  );

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    service = ExchangeRateService.forTesting(db);
    previousSettings = Map.of(appStateSettings);
    await service.changePreferredCurrency('EUR');

    for (final code in ['EUR', 'USD', 'GBP']) {
      await db
          .into(db.currencies)
          .insert(
            CurrencyInDB(
              code: code,
              name: code,
              symbol: code,
              decimalPlaces: 2,
              isDefault: true,
              type: 0,
            ),
          );
    }

    final yesterday = today.subtract(const Duration(days: 1));
    await save('usd', 'USD', yesterday, 1.1);
    await save('gbp', 'GBP', yesterday, 0.8);
  });

  tearDown(() async {
    await db.close();
    appStateSettings
      ..clear()
      ..addAll(previousSettings);
  });

  test(
    'receipt conversion uses the latest quote at the purchase date',
    () async {
      await save('usd-today', 'USD', today, 1.4);
      final yesterday = today.subtract(const Duration(days: 1));

      expect(
        await service.findExchangeRate(
          fromCurrency: 'USD',
          toCurrency: 'EUR',
          date: yesterday,
        ),
        1.1,
      );
      expect(
        await service.findExchangeRate(
          fromCurrency: 'EUR',
          toCurrency: 'USD',
          date: today,
        ),
        closeTo(1 / 1.4, 1e-10),
      );
      expect(
        await service.findExchangeRate(
          fromCurrency: 'USD',
          toCurrency: 'GBP',
          date: yesterday,
        ),
        closeTo(1.1 / 0.8, 1e-10),
      );
    },
  );

  test(
    'receipt conversion requires valid quotes for both foreign currencies',
    () async {
      expect(
        await service.findExchangeRate(
          fromCurrency: 'USD',
          toCurrency: 'GBP',
          date: today.subtract(const Duration(days: 2)),
        ),
        isNull,
      );

      await save('gbp-today', 'GBP', today, 0);
      expect(
        await service.findExchangeRate(
          fromCurrency: 'USD',
          toCurrency: 'GBP',
          date: today,
        ),
        isNull,
      );

      await db.delete(db.userSettings).go();
      expect(
        await service.findExchangeRate(
          fromCurrency: 'USD',
          toCurrency: 'EUR',
          date: today,
        ),
        isNull,
      );
    },
  );

  test('pending old-base quotes cannot repopulate cleared rates', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final pending = sync((_) {
      started.complete();
      return response.future;
    });
    await started.future;

    await service.changePreferredCurrency('GBP');
    expect(await db.select(db.exchangeRates).get(), isEmpty);
    await save('new-base', 'USD', today, 7.7);
    response.complete(quote());
    final result = await pending;

    expect(result.addedRates, 0);
    expect(result.connectionFailed, isFalse);
    expect(result.unavailableCurrencies, isEmpty);
    final rates = await db.select(db.exchangeRates).get();
    expect(rates, hasLength(1));
    expect(rates.single.id, 'new-base');
    expect(rates.single.exchangeRate, 7.7);
    expect((await db.select(db.userSettings).getSingle()).settingValue, 'GBP');
    expect(appStateSettings[SettingKey.preferredCurrency], 'GBP');
  });

  test('a base change clears quotes inserted before it commits', () async {
    expect(
      await service.insertExchangeRateIfMissing(
        ExchangeRateInDB(
          id: 'quote',
          date: today,
          currencyCode: 'USD',
          exchangeRate: 1.2,
        ),
        expectedBaseCurrency: 'EUR',
      ),
      isTrue,
    );

    await service.changePreferredCurrency('GBP');

    expect(await db.select(db.exchangeRates).get(), isEmpty);
  });

  test('keeping the same base does not delete rates', () async {
    appStateSettings[SettingKey.preferredCurrency] = 'USD';
    final before = await db.select(db.exchangeRates).get();

    await service.changePreferredCurrency('EUR');
    expect(await db.select(db.exchangeRates).get(), before);
    expect(appStateSettings[SettingKey.preferredCurrency], 'EUR');
  });

  test(
    'a failed rate deletion rolls back the base and leaves cache intact',
    () async {
      final before = await db.select(db.exchangeRates).get();
      await db.customStatement('''
      CREATE TRIGGER fail_rate_delete BEFORE DELETE ON exchangeRates
      BEGIN SELECT RAISE(ABORT, 'test deletion failure'); END
    ''');

      await expectLater(
        service.changePreferredCurrency('GBP'),
        throwsA(isA<SqliteException>()),
      );

      expect(
        (await db.select(db.userSettings).getSingle()).settingValue,
        'EUR',
      );
      expect(appStateSettings[SettingKey.preferredCurrency], 'EUR');
      expect(await db.select(db.exchangeRates).get(), before);
    },
  );

  test('inserts use the persisted base rather than the cached base', () async {
    appStateSettings[SettingKey.preferredCurrency] = 'GBP';

    final result = await sync((_) async => quote());

    expect(result.addedRates, 2);
    expect(result.connectionFailed, isFalse);
  });

  test('a missing persisted base rejects fetched rates', () async {
    await db.delete(db.userSettings).go();

    final result = await sync((_) async => quote());

    expect(result.addedRates, 0);
    expect(await service.getExchangeRateItem('USD', today).first, isNull);
    expect(await service.getExchangeRateItem('GBP', today).first, isNull);
  });

  test('clearing all rates removes history but preserves currencies', () async {
    await save('usd-today', 'USD', today, 1.2);
    await save('gbp-today', 'GBP', today, 0.9);
    final currenciesBefore = await db.select(db.currencies).get();

    expect(await service.deleteExchangeRates(), 4);
    expect(await db.select(db.exchangeRates).get(), isEmpty);
    expect(await service.getExchangeRates().first, isEmpty);
    expect(await db.select(db.currencies).get(), currenciesBefore);
  });

  test(
    'one snapshot fills all tracked currencies and a repeat needs no network',
    () async {
      var requests = 0;
      Future<http.Response> respond(http.Request request) async {
        requests++;
        return quote();
      }

      final result = await sync(respond);

      expect(result.addedRates, 2);
      expect(result.unavailableCurrencies, isEmpty);
      expect(result.connectionFailed, isFalse);
      final usd = await service.getExchangeRateItem('USD', today).first;
      final gbp = await service.getExchangeRateItem('GBP', today).first;
      expect(usd!.exchangeRate, 1.2);
      expect(gbp!.exchangeRate, closeTo(1.5, 1e-10));
      expect((await sync(respond)).addedRates, 0);
      expect(requests, 1);
    },
  );

  test('never overwrites a rate saved for today', () async {
    await save('manual', 'USD', today, 9.9);

    final result = await sync((_) async => quote());

    expect(result.addedRates, 1);
    final usd = await service.getExchangeRateItem('USD', today).first;
    expect(usd!.exchangeRate, 9.9);
  });

  test('a manual edit during download takes priority', () async {
    final result = await sync((_) async {
      await save('manual', 'USD', today, 7.5);
      return quote();
    });

    expect(result.addedRates, 1);
    final usd = await service.getExchangeRateItem('USD', today).first;
    expect(usd!.exchangeRate, 7.5);
  });

  test('an unpublished day does not fill history with another date', () async {
    final result = await sync((_) async => http.Response('', 404));

    expect(result.unavailableCurrencies, unorderedEquals(['GBP', 'USD']));
    expect(result.connectionFailed, isFalse);
    expect(await db.select(db.exchangeRates).get(), hasLength(2));
  });

  test('repeated sync skips current rates but still reports ANG', () async {
    await db
        .into(db.currencies)
        .insert(
          const CurrencyInDB(
            code: 'ANG',
            name: 'ANG',
            symbol: 'ANG',
            decimalPlaces: 2,
            isDefault: true,
            type: 0,
          ),
        );
    await save('ang', 'ANG', today.subtract(const Duration(days: 1)), 0.02);
    Future<http.Response> respond(http.Request request) async => quote();

    final first = await sync(respond);
    expect(first.addedRates, 2);
    expect(first.unavailableCurrencies, ['ANG']);

    final second = await sync(respond);
    expect(second.addedRates, 0);
    expect(second.unavailableCurrencies, ['ANG']);
    expect(second.connectionFailed, isFalse);
    expect(
      (await service
              .getExchangeRateItem(
                'ANG',
                today.subtract(const Duration(days: 1)),
              )
              .first)!
          .exchangeRate,
      0.02,
    );
  });

  test('reports a currency absent from a partial snapshot', () async {
    final result = await sync(
      (_) async =>
          http.Response('{"date":"2026-10-29","usd":{"usd":1,"eur":1.2}}', 200),
    );

    expect(result.addedRates, 1);
    expect(result.unavailableCurrencies, ['GBP']);
    expect(result.connectionFailed, isFalse);
  });

  test(
    'reports a connection failure without hiding it as unavailable',
    () async {
      final result = await sync(
        (_) async => throw const SocketException('off'),
      );

      expect(result.addedRates, 0);
      expect(result.unavailableCurrencies, isEmpty);
      expect(result.connectionFailed, isTrue);
    },
  );
}
