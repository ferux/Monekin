import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:json_annotation/json_annotation.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';

part 'moex_provider.g.dart';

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

    final security = _quoteRow(data?.securities?.rows(_quoteColumns), secid);
    if (security == null) return null;

    final currency = _currencyCode(security.currency);
    if (currency == null) return null;

    final market = _quoteRow(data?.marketData?.rows(_marketColumns), secid);
    final nowInMoscow = _now().toUtc().add(_moscowOffset);
    final marketTime = _parseDate(market?.systemTime, dateOnly: false);
    final recentMarketPrice = _isRecent(marketTime, nowInMoscow)
        ? _positivePrice(market?.lastPrice) ??
              _positivePrice(market?.currentPrice)
        : null;

    final today = DateTime.utc(
      nowInMoscow.year,
      nowInMoscow.month,
      nowInMoscow.day,
    );
    final previousDate = _parseDate(security.previousDate, dateOnly: true);
    final price =
        recentMarketPrice ??
        (_isRecent(previousDate, today)
            ? _positivePrice(security.previousPrice)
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
    final rows = data?.securities?.rows(_catalogColumns);
    if (rows == null) {
      _catalog = null;
      return const [];
    }

    final instruments = <_Instrument>[];
    for (final row in rows) {
      final secid = _trimmedText(row.securityId);
      if (row.boardId != _board ||
          secid == null ||
          !_secidPattern.hasMatch(secid)) {
        continue;
      }

      final quoteType = switch (row.securityType) {
        '1' || '2' || 'D' => 'EQUITY',
        'J' => 'ETF',
        _ => null,
      };
      if (quoteType == null) continue;

      final shortName = row.shortName;
      final name = row.name;
      final latinName = row.latinName;
      final isin = row.isin;
      instruments.add(
        _Instrument(
          result: MarketSearchResult(
            symbol: '$secid.ME',
            name: name ?? shortName ?? latinName ?? secid,
            quoteType: quoteType,
            exchange: 'MISX',
            exchangeName: 'MOEX',
            currencyCode: _currencyCode(row.currency),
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

  Future<_IssResponse?> _request(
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
      return data is Map<String, dynamic> ? _IssResponse.fromJson(data) : null;
    } on Exception {
      return null;
    }
  }

  static _IssRow? _quoteRow(Iterable<_IssRow>? rows, String secid) => rows
      ?.where((row) => row.securityId == secid && row.boardId == _board)
      .firstOrNull;

  static String _normalize(String value) =>
      value.trim().toLowerCase().replaceAll('ё', 'е');

  static String? _currencyCode(String? currency) {
    if (currency == 'SUR') return 'RUB';
    return currency != null && _currencyPattern.hasMatch(currency)
        ? currency
        : null;
  }

  static double? _positivePrice(num? value) =>
      value != null && value.isFinite && value > 0 ? value.toDouble() : null;

  static bool _isRecent(DateTime? date, DateTime now) {
    if (date == null) return false;
    final age = now.difference(date);
    return !age.isNegative && age <= _maxPriceAge;
  }

  // Interpret offsetless ISS dates and timestamps in Moscow local time.
  static DateTime? _parseDate(String? value, {required bool dateOnly}) {
    final length = dateOnly ? 10 : 19;
    if (value == null || value.length != length) return null;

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

@JsonSerializable(createToJson: false)
class _IssResponse {
  const _IssResponse({this.securities, this.marketData});

  factory _IssResponse.fromJson(Map<String, dynamic> json) =>
      _$IssResponseFromJson(json);

  @JsonKey(fromJson: _readTable)
  final _IssTable? securities;
  @JsonKey(name: 'marketdata', fromJson: _readTable)
  final _IssTable? marketData;
}

@JsonSerializable(createToJson: false)
class _IssTable {
  const _IssTable({this.columns, this.data});

  factory _IssTable.fromJson(Map<String, dynamic> json) =>
      _$IssTableFromJson(json);

  @JsonKey(fromJson: _readColumns)
  final List<String>? columns;
  @JsonKey(fromJson: _readData)
  final List<Object?>? data;

  Iterable<_IssRow>? rows(List<String> requiredColumns) {
    final names = columns;
    final values = data;
    if (names == null ||
        values == null ||
        !requiredColumns.every(names.contains)) {
      return null;
    }

    // ISS rows are positional. Bind them to the returned column names first.
    return values
        .whereType<List<Object?>>()
        .where((row) => row.length == names.length)
        .map((row) => _IssRow.fromJson(Map.fromIterables(names, row)));
  }
}

@JsonSerializable(createToJson: false)
class _IssRow {
  const _IssRow({
    this.securityId,
    this.boardId,
    this.shortName,
    this.name,
    this.latinName,
    this.isin,
    this.currency,
    this.securityType,
    this.previousPrice,
    this.previousDate,
    this.lastPrice,
    this.currentPrice,
    this.systemTime,
  });

  factory _IssRow.fromJson(Map<String, dynamic> json) => _$IssRowFromJson(json);

  @JsonKey(name: 'SECID', fromJson: _rawText)
  final String? securityId;
  @JsonKey(name: 'BOARDID', fromJson: _rawText)
  final String? boardId;
  @JsonKey(name: 'SHORTNAME', fromJson: _trimmedText)
  final String? shortName;
  @JsonKey(name: 'SECNAME', fromJson: _trimmedText)
  final String? name;
  @JsonKey(name: 'LATNAME', fromJson: _trimmedText)
  final String? latinName;
  @JsonKey(name: 'ISIN', fromJson: _trimmedText)
  final String? isin;
  @JsonKey(name: 'CURRENCYID', fromJson: _trimmedText)
  final String? currency;
  @JsonKey(name: 'SECTYPE', fromJson: _rawText)
  final String? securityType;
  @JsonKey(name: 'PREVPRICE', fromJson: _number)
  final num? previousPrice;
  @JsonKey(name: 'PREVDATE', fromJson: _rawText)
  final String? previousDate;
  @JsonKey(name: 'LAST', fromJson: _number)
  final num? lastPrice;
  @JsonKey(name: 'LCURRENTPRICE', fromJson: _number)
  final num? currentPrice;
  @JsonKey(name: 'SYSTIME', fromJson: _rawText)
  final String? systemTime;
}

_IssTable? _readTable(Object? value) =>
    value is Map<String, dynamic> ? _IssTable.fromJson(value) : null;

List<String>? _readColumns(Object? value) {
  if (value is! List<Object?> || value.any((element) => element is! String)) {
    return null;
  }
  return value.cast<String>();
}

List<Object?>? _readData(Object? value) =>
    value is List<Object?> ? value : null;

String? _rawText(Object? value) => value is String ? value : null;

String? _trimmedText(Object? value) {
  final text = _rawText(value)?.trim();
  return text != null && text.isNotEmpty ? text : null;
}

num? _number(Object? value) => value is num ? value : null;
