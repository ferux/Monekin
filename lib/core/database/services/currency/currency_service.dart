import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/utils/logger.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class CurrencyService {
  final AppDB db;

  CurrencyService._(this.db);
  static final CurrencyService instance = CurrencyService._(AppDB.instance);

  Future<int> insertCurrency(CurrencyInDB currency) {
    return db.into(db.currencies).insert(currency);
  }

  // Deleting or renaming a code cascades through upstream foreign keys.
  // Saved valuations retain their original currency codes and precision.
  static const _noValuations = '''
    NOT EXISTS (SELECT 1 FROM ferux_snapshot_prices
                WHERE account_currency = ?1 OR security_currency = ?1)
    AND NOT EXISTS (SELECT 1 FROM accountSnapshots s
                    JOIN accounts a ON a.id = s.accountID WHERE a.currencyId = ?1)
  ''';

  static const _unusedCurrency =
      '''
        isDefault = 0 AND $_noValuations
        AND NOT EXISTS (SELECT 1 FROM accounts WHERE currencyId = ?1)
        AND NOT EXISTS (SELECT 1 FROM securities WHERE currencyId = ?1)
        AND NOT EXISTS (SELECT 1 FROM assets WHERE currencyId = ?1)
        AND NOT EXISTS (SELECT 1 FROM debts WHERE currencyId = ?1)
        AND NOT EXISTS (SELECT 1 FROM ferux_transactions WHERE currency_code = ?1)
        AND NOT EXISTS (SELECT 1 FROM userSettings
                        WHERE settingKey = ?2 AND settingValue = ?1)
      ''';

  List<Variable> _currencyParameters(String code) => [
    Variable.withString(code),
    Variable.withString(SettingKey.preferredCurrency.name),
  ];

  Future<int> deleteCurrency(String currencyCode) {
    return db.customUpdate(
      'DELETE FROM currencies WHERE code = ?1 AND $_unusedCurrency',
      variables: _currencyParameters(currencyCode),
      updates: {db.currencies, db.exchangeRates},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> updateCurrency(String currencyCode, CurrencyInDB currency) {
    return db.customUpdate(
      '''
      UPDATE currencies SET code = ?3, name = ?4, symbol = ?5, decimalPlaces = ?6, type = ?7
      WHERE code = ?1
        AND (code = ?3 OR ($_unusedCurrency))
        AND (decimalPlaces = ?6 OR $_noValuations)
      ''',
      variables: [
        ..._currencyParameters(currencyCode),
        Variable.withString(currency.code),
        Variable.withString(currency.name),
        Variable.withString(currency.symbol),
        Variable.withInt(currency.decimalPlaces),
        Variable.withInt(currency.type),
      ],
      updates: {
        db.currencies,
        if (currencyCode != currency.code) db.exchangeRates,
      },
      updateKind: UpdateKind.update,
    );
  }

  Future<bool> saveCurrencyAndRates({
    required String code,
    CurrencyInDB? currency,
    required Iterable<String> removedIds,
    required Iterable<ExchangeRateInDB> rates,
  }) {
    return db.transaction(() async {
      if (currency != null && await updateCurrency(code, currency) == 0) {
        return false;
      }

      final service = ExchangeRateService.instance;
      for (final id in removedIds) {
        await service.deleteExchangeRateById(id);
      }
      for (final rate in rates) {
        await service.insertOrUpdateExchangeRate(
          rate.copyWith(currencyCode: currency?.code ?? code),
        );
      }
      return true;
    });
  }

  /// Get all the currencies available in the app, regardless if the user is using them or not.
  /// This include the default currencies that come with the app and the ones added by the user.
  Stream<List<Currency>?> getAllCurrencies() {
    return db
        .select(db.currencies)
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watch();
  }

  /// Get a currency by its code
  Stream<Currency?> getCurrencyByCode(String code) {
    return (db.select(db.currencies)..where((a) => a.code.equals(code)))
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watchSingleOrNull();
  }

  Stream<List<Currency>?> searchCurrencies(String? toSearch) {
    if (toSearch == null || toSearch.trim() == '') return getAllCurrencies();

    toSearch = '%${toSearch.trim()}%';

    return (db.select(db.currencies)
          ..where((a) => a.code.like(toSearch!) | a.name.like(toSearch)))
        .map((e) => Currency.fromDB(currencyInDB: e))
        .watch();
  }

  /// Get the preferred currency of the user. If not set, get the device default currency
  ///
  /// If you want to just get the code of the preferred currency, use
  /// `appStateSettings[SettingKey.preferredCurrency]` instead.
  Stream<Currency> ensureAndGetPreferredCurrency({
    bool listenToChanges = true,
  }) {
    final currencyCode = appStateSettings[SettingKey.preferredCurrency];

    if (!listenToChanges && currencyCode != null) {
      return getCurrencyByCode(currencyCode).map((currency) => currency!);
    }

    final settingService = UserSettingService.instance;

    return settingService
        .getSettingFromDB(SettingKey.preferredCurrency)
        .asyncMap((currencyCode) async {
          if (currencyCode == null) {
            currencyCode = await getDeviceDefaultCurrencyCode();

            await settingService.setItem(
              SettingKey.preferredCurrency,
              currencyCode,
            );
          }

          return (await getCurrencyByCode(currencyCode).first)!;
        });
  }

  /// Load the initial default app currencies from the seeder json file
  Future<dynamic> _getInitialCurrencies() async {
    String defaultCurrencies = await rootBundle.loadString(
      'assets/sql/initial_currencies.json',
    );

    return jsonDecode(defaultCurrencies);
  }

  Future<String> getDeviceDefaultCurrencyCode() async {
    const defaultCurrencyCode = 'USD';

    try {
      String? currentCountryCode =
          WidgetsBinding.instance.platformDispatcher.locale.countryCode;

      if (currentCountryCode == null) {
        return defaultCurrencyCode;
      }

      dynamic json = await _getInitialCurrencies();

      for (final currency in json) {
        if (currency['countryCodes'] != null &&
            (currency['countryCodes'] as List).contains(currentCountryCode)) {
          return currency['code'] as String;
        }
      }
    } catch (e) {
      Logger.printDebug('Error getting default currency: ' + e.toString());
    }

    return defaultCurrencyCode;
  }

  /// Get the `assets/sql/initial_currencies.json` file and seed the user currencies with its info, based
  /// on the current language of the device.
  ///
  /// This function is called only when the user database is created.
  Future<void> initializeCurrencies() async {
    dynamic json = await _getInitialCurrencies();

    // The category initialization is done before the app language is set, so we need to trigger this:
    String systemLang = AppLocaleUtils.findDeviceLocale().languageCode;

    if (!AppLocaleUtils.supportedLocalesRaw.any((lang) => lang == systemLang)) {
      systemLang = 'en';
    }

    for (final currency in json) {
      final currencyToPush = CurrencyInDB(
        name: currency['names'][systemLang] ?? currency['names']['en'],
        symbol: currency['symbol'],
        code: currency['code'],
        decimalPlaces: currency['decimalPlaces'] ?? 2,
        isDefault: true,
        type: currency['type'] ?? 0,
      );

      await db.into(db.currencies).insert(currencyToPush);
    }
  }
}
