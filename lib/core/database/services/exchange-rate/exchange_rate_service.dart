import 'package:drift/drift.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/database/utils/converters/date_converters.dart';
import 'package:monekin/core/models/exchange-rate/exchange_rate.dart';
import 'package:rxdart/rxdart.dart';

import '../../app_db.dart';

class ExchangeRateService {
  final AppDB db;

  ExchangeRateService._(this.db);
  static final ExchangeRateService instance = ExchangeRateService._(
    AppDB.instance,
  );

  /// Creates a service bound to a specific (test) database.
  ExchangeRateService.forTesting(AppDB db) : this._(db);

  /// Changes the manager's base currency and clears its rates atomically.
  Future<void> changePreferredCurrency(String currencyCode) async {
    await db.transaction(() async {
      final previous =
          await (db.select(db.userSettings)..where(
                (s) => s.settingKey.equalsValue(SettingKey.preferredCurrency),
              ))
              .getSingleOrNull();
      if (previous?.settingValue == currencyCode) return;

      await db
          .into(db.userSettings)
          .insert(
            UserSetting(
              settingKey: SettingKey.preferredCurrency,
              settingValue: currencyCode,
            ),
            mode: InsertMode.insertOrReplace,
          );
      await deleteExchangeRates();
    });

    appStateSettings[SettingKey.preferredCurrency] = currencyCode;
  }

  /// Inserts only if the base currency still matches and the date has no rate.
  Future<bool> insertExchangeRateIfMissing(
    ExchangeRateInDB rate, {
    required String expectedBaseCurrency,
  }) {
    return db.transaction(() async {
      final preferred =
          await (db.select(db.userSettings)..where(
                (s) => s.settingKey.equalsValue(SettingKey.preferredCurrency),
              ))
              .getSingleOrNull();
      if (preferred?.settingValue != expectedBaseCurrency) return false;

      final inserted = await db
          .into(db.exchangeRates)
          .insertReturningOrNull(rate, mode: InsertMode.insertOrIgnore);

      return inserted != null;
    });
  }

  Future<int> insertOrUpdateExchangeRate(ExchangeRateInDB toInsert) async {
    final elToCompare = (await (getLastExchangeRateOf(
      currencyCode: toInsert.currencyCode,
    )).first);

    if (elToCompare != null &&
        DateUtils.isSameDay(elToCompare.date, toInsert.date)) {
      toInsert = toInsert.copyWith(id: elToCompare.id);
    }

    return db
        .into(db.exchangeRates)
        .insert(toInsert, mode: InsertMode.insertOrReplace);
  }

  Future<int> deleteExchangeRates({String? currencyCode}) {
    return (db.delete(db.exchangeRates)..where(
          (e) => currencyCode != null
              ? e.currencyCode.equals(currencyCode)
              : e.currencyCode.isNotNull(),
        ))
        .go();
  }

  Future<int> deleteExchangeRateById(String id) {
    return (db.delete(db.exchangeRates)..where((e) => e.id.equals(id))).go();
  }

  /// Get the last exchange rates for all the currencies that the user have in the list of exchange rates
  Stream<List<ExchangeRate>> getExchangeRates({double? limit}) {
    limit ??= -1;

    return db.getLastExchangeRates(limit: limit).watch();
  }

  /// Get the exchange rate for a given currency at a specific date, if exists.
  ///
  /// **IMPORTANT:** If there are no exchange rates for the specified date, it will return
  /// null, even if there are exchange rates for the same currency in previous dates.
  /// If you want to get the last exchange rate before a specified date, use [getLastExchangeRateOf]
  Stream<ExchangeRate?> getExchangeRateItem(
    String currencyCode,
    DateTime date,
  ) {
    return db
        .getExchangeRates(
          predicate: (e, currency) =>
              e.currencyCode.equals(currencyCode) &
              e.date.equals(DateFormat('yyyy-MM-dd').format(date)),
          limit: 1,
        )
        .watchSingleOrNull();
  }

  /// Get all the exchange rates that a currency have in the app
  Stream<List<ExchangeRate>> getExchangeRatesOf(
    String currencyCode, {
    double? limit,
  }) {
    limit ??= -1;

    return db
        .getExchangeRates(
          predicate: (e, currency) => e.currencyCode.equals(currencyCode),
          limit: limit,
        )
        .watch();
  }

  /// Get the last exchange rate before a specified date, for a given currency. If the date is not provided, the current date is used
  Stream<ExchangeRate?> getLastExchangeRateOf({
    required String currencyCode,
    DateTime? date,
  }) {
    return _lastExchangeRate(
      currencyCode,
      date ?? DateTime.now(),
    ).watchSingleOrNull();
  }

  Selectable<ExchangeRate> _lastExchangeRate(
    String currencyCode,
    DateTime date,
  ) {
    return db.getExchangeRates(
      predicate: (e, currency) =>
          e.currencyCode.equals(currencyCode) &
          e.date.isSmallerOrEqualValue(const DateTypeConverter().toSql(date)),
      limit: 1,
    );
  }

  /// The latest available historical rate, or null if either quote is missing.
  Future<double?> findExchangeRate({
    required String fromCurrency,
    required String toCurrency,
    required DateTime date,
  }) async {
    if (fromCurrency == toCurrency) return 1;

    return _conversion(fromCurrency, toCurrency, date).getSingleOrNull();
  }

  /// Follow changes in both quotes and their base as one consistent conversion.
  Stream<double?> watchExchangeRate({
    required String fromCurrency,
    required String toCurrency,
    required DateTime date,
  }) {
    if (fromCurrency == toCurrency) return Stream.value(1);

    return _conversion(
      fromCurrency,
      toCurrency,
      date,
    ).watchSingleOrNull().distinct();
  }

  Selectable<double?> _conversion(String from, String to, DateTime date) {
    final settings = db.userSettings;
    final quotes = db.exchangeRates;
    final day = const DateTypeConverter().toSql(date);

    Expression<double> quote(String code) {
      final latest = db.selectOnly(quotes)
        ..addColumns([quotes.exchangeRate])
        ..where(
          quotes.currencyCode.equals(code) &
              quotes.date.isSmallerOrEqualValue(day),
        )
        ..orderBy([OrderingTerm.desc(quotes.date)])
        ..limit(1);
      return subqueryExpression<double>(latest);
    }

    final source = quote(from);
    final destination = quote(to);
    final query = db.selectOnly(settings)
      ..addColumns([settings.settingValue, source, destination])
      ..where(settings.settingKey.equalsValue(SettingKey.preferredCurrency));

    return query.map((row) {
      final preferred = row.read(settings.settingValue);
      final fromRate = from == preferred ? 1.0 : row.read(source);
      final toRate = to == preferred ? 1.0 : row.read(destination);
      if (fromRate == null || toRate == null || fromRate <= 0 || toRate <= 0) {
        return null;
      }

      final rate = fromRate / toRate;
      return rate.isFinite && rate > 0 ? rate : null;
    });
  }

  Stream<double> calculateExchangeRateToPreferredCurrency({
    required String fromCurrency,
    num amount = 1,
    DateTime? date,
  }) {
    if (amount == 0) {
      return Stream.value(0);
    }

    date ??= DateTime.now();

    return getLastExchangeRateOf(currencyCode: fromCurrency, date: date)
        .map((event) => event?.exchangeRate ?? 1)
        .map((excRate) => excRate * amount);
  }

  Stream<double> calculateExchangeRate({
    required String fromCurrency,
    required String toCurrency,
    num amount = 1,
    DateTime? date,
  }) {
    date ??= DateTime.now();

    final fromExchangeRate = getLastExchangeRateOf(
      currencyCode: fromCurrency,
      date: date,
    ).map((event) => event?.exchangeRate ?? 1);
    final toExchangeRate = getLastExchangeRateOf(
      currencyCode: toCurrency,
      date: date,
    ).map((event) => event?.exchangeRate ?? 1);

    return Rx.combineLatest2(
      fromExchangeRate,
      toExchangeRate,
      (a, b) => (a / b) * amount,
    );
  }
}
