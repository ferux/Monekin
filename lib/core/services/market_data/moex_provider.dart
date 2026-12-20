import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:monekin/core/services/market_data/market_data_provider.dart';

class MoexProvider extends MarketDataProvider {
  MoexProvider({required http.Client client, DateTime Function()? now})
    : _http = client,
      _now = now ?? DateTime.now;

  static const _host = 'iss.moex.com';
  static const _board = 'TQBR';
  static const _boardPath = '/iss/engines/stock/markets/shares/boards/$_board';
  static const _timeout = Duration(seconds: 8);
  static const _maxPriceAge = Duration(days: 14);
  static const _moscowOffset = Duration(hours: 3);
  static const _catalogColumns = [
    'SECID',
    'BOARDID',
    'SHORTNAME',
    'SECNAME',
    'LATNAME',
    'ISIN',
    'CURRENCYID',
    'SECTYPE',
  ];
  static const _quoteColumns = [
    'SECID',
    'BOARDID',
    'PREVPRICE',
    'PREVDATE',
    'CURRENCYID',
  ];
  static const _marketColumns = [
    'SECID',
    'BOARDID',
    'LAST',
    'LCURRENTPRICE',
    'SYSTIME',
  ];
  static final _secidPattern = RegExp(r'^[A-Z0-9][A-Z0-9_-]{0,31}$');
  static final _currencyPattern = RegExp(r'^[A-Z]{3}$');

  final http.Client _http;
  final DateTime Function() _now;
  Future<List<_Instrument>>? _catalog;

  @override
  String get id => 'moex';

  @override
  Future<List<MarketSearchResult>> search(String query, {int limit = 8}) async {
    var needle = _normalize(query);
    if (needle.endsWith('.me')) needle = needle.substring(0, needle.length - 3);
    if (needle.isEmpty || limit <= 0) return const [];

    final catalog = await (_catalog ??= _loadCatalog());
    final matches = <({int rank, MarketSearchResult result})>[];
    for (final item in catalog) {
      final rank = item.rankFor(needle);
      if (rank != null) matches.add((rank: rank, result: item.result));
    }

    matches.sort((a, b) {
      final rankOrder = a.rank.compareTo(b.rank);
      return rankOrder != 0
          ? rankOrder
          : a.result.symbol.compareTo(b.result.symbol);
    });
    return matches.take(limit).map((match) => match.result).toList();
  }

  @override
  Future<MarketQuote?> getQuote(String symbol) async {
    final ticker = symbol.trim().toUpperCase();
    if (!ticker.endsWith('.ME')) return null;

    final secid = ticker.substring(0, ticker.length - 3);
    if (!_secidPattern.hasMatch(secid)) return null;

    final data = await _request('$_boardPath/securities/$secid.json', {
      'iss.only': 'securities,marketdata',
      'securities.columns': _quoteColumns.join(','),
      'marketdata.columns': _marketColumns.join(','),
    });

    final security = _quoteRow(
      _table(data?['securities'], _quoteColumns),
      secid,
    );
    if (security == null) return null;

    final currency = _currencyCode(_text(security['CURRENCYID']));
    if (currency == null) return null;

    final market = _quoteRow(
      _table(data?['marketdata'], _marketColumns),
      secid,
    );
    final nowInMoscow = _now().toUtc().add(_moscowOffset);
    final marketTime = _parseDate(market?['SYSTIME'], dateOnly: false);
    final recentMarketPrice = _isRecent(marketTime, nowInMoscow)
        ? _positivePrice(market?['LAST']) ??
              _positivePrice(market?['LCURRENTPRICE'])
        : null;

    final today = DateTime.utc(
      nowInMoscow.year,
      nowInMoscow.month,
      nowInMoscow.day,
    );
    final previousDate = _parseDate(security['PREVDATE'], dateOnly: true);
    final price =
        recentMarketPrice ??
        (_isRecent(previousDate, today)
            ? _positivePrice(security['PREVPRICE'])
            : null);
    if (price == null) return null;

    return MarketQuote(symbol: ticker, currencyCode: currency, price: price);
  }

  @override
  String? logoUrl(String symbol) => null;

  Future<List<_Instrument>> _loadCatalog() async {
    final data = await _request('$_boardPath/securities.json', {
      'iss.only': 'securities',
      'securities.columns': _catalogColumns.join(','),
    });
    final rows = _table(data?['securities'], _catalogColumns);
    if (rows == null) {
      _catalog = null;
      return const [];
    }

    final instruments = <_Instrument>[];
    for (final row in rows) {
      final secid = _text(row['SECID']);
      if (row['BOARDID'] != _board ||
          secid == null ||
          !_secidPattern.hasMatch(secid)) {
        continue;
      }

      final quoteType = switch (row['SECTYPE']) {
        '1' || '2' || 'D' => 'EQUITY',
        'J' => 'ETF',
        _ => null,
      };
      if (quoteType == null) continue;

      final shortName = _text(row['SHORTNAME']);
      final name = _text(row['SECNAME']);
      final latinName = _text(row['LATNAME']);
      final isin = _text(row['ISIN']);
      instruments.add(
        _Instrument(
          result: MarketSearchResult(
            symbol: '$secid.ME',
            name: name ?? shortName ?? latinName ?? secid,
            quoteType: quoteType,
            exchange: 'MISX',
            exchangeName: 'MOEX',
            currencyCode: _currencyCode(_text(row['CURRENCYID'])),
          ),
          secid: _normalize(secid),
          isin: isin == null ? null : _normalize(isin),
          searchNames: [
            shortName,
            name,
            latinName,
          ].whereType<String>().map(_normalize).toList(),
        ),
      );
    }
    if (instruments.isEmpty) _catalog = null;
    return instruments;
  }

  Future<Map<String, Object?>?> _request(
    String path,
    Map<String, String> params,
  ) async {
    final request = http.Request(
      'GET',
      Uri.https(_host, path, {'iss.meta': 'off', ...params}),
    )..followRedirects = false;

    try {
      final response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_timeout);
      if (response.statusCode != 200) return null;

      final data = jsonDecode(utf8.decode(response.bodyBytes));
      return data is Map<String, Object?> ? data : null;
    } on Exception {
      return null;
    }
  }

  static List<Map<String, Object?>>? _table(
    Object? value,
    List<String> requiredColumns,
  ) {
    if (value is! Map<String, Object?>) return null;

    final columns = value['columns'];
    final data = value['data'];
    if (columns is! List<Object?> ||
        data is! List<Object?> ||
        !requiredColumns.every(columns.contains) ||
        columns.any((column) => column is! String)) {
      return null;
    }
    final names = columns.cast<String>();

    return [
      for (final row in data)
        if (row is List<Object?> && row.length == names.length)
          Map.fromIterables(names, row),
    ];
  }

  static Map<String, Object?>? _quoteRow(
    List<Map<String, Object?>>? table,
    String secid,
  ) => table
      ?.where((row) => row['SECID'] == secid && row['BOARDID'] == _board)
      .firstOrNull;

  static String _normalize(String value) =>
      value.trim().toLowerCase().replaceAll('ё', 'е');

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static String? _currencyCode(String? currency) {
    if (currency == 'SUR') return 'RUB';
    return currency != null && _currencyPattern.hasMatch(currency)
        ? currency
        : null;
  }

  static double? _positivePrice(Object? value) =>
      value is num && value.isFinite && value > 0 ? value.toDouble() : null;

  static bool _isRecent(DateTime? date, DateTime now) {
    if (date == null) return false;
    final age = now.difference(date);
    return !age.isNegative && age <= _maxPriceAge;
  }

  // Interpret offsetless ISS dates and timestamps in Moscow local time.
  static DateTime? _parseDate(Object? value, {required bool dateOnly}) {
    final length = dateOnly ? 10 : 19;
    if (value is! String || value.length != length) return null;

    final normalized = value.replaceFirst(' ', 'T');
    final date = DateTime.tryParse(
      dateOnly ? '${normalized}T00:00:00Z' : '${normalized}Z',
    );
    if (date == null || !date.toIso8601String().startsWith(normalized)) {
      return null;
    }
    return date;
  }
}

class _Instrument {
  const _Instrument({
    required this.result,
    required this.secid,
    required this.isin,
    required this.searchNames,
  });

  final MarketSearchResult result;
  final String secid;
  final String? isin;
  final List<String> searchNames;

  int? rankFor(String query) {
    if (query == secid || query == isin) return 0;

    final fields = [secid, ?isin, ...searchNames];
    if (fields.any((field) => field.startsWith(query))) return 1;
    if (fields.any((field) => field.contains(query))) return 2;
    return null;
  }
}
