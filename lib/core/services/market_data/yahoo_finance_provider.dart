import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:json_annotation/json_annotation.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';

part 'yahoo_finance_provider.g.dart';

/// [MarketDataProvider] backed by Yahoo Finance's public JSON endpoints. No API
/// key is required.
class YahooFinanceProvider implements MarketDataProvider {
  YahooFinanceProvider({http.Client? client, DateTime Function()? now})
    : _client = client ?? http.Client(),
      _now = now ?? DateTime.now;

  final http.Client _client;
  final DateTime Function() _now;

  static const _base = 'https://query1.finance.yahoo.com';

  // Yahoo rejects requests without a browser-like User-Agent.
  static const _headers = {
    'User-Agent': 'Mozilla/5.0 (compatible; Monekin/1.0; +https://monekin.app)',
    'Accept': 'application/json',
  };

  static const _timeout = Duration(seconds: 8);
  static const _maxQuoteAge = Duration(days: 14);

  static const _supportedTypes = {
    'EQUITY',
    'ETF',
    'MUTUALFUND',
    'CRYPTOCURRENCY',
  };

  @override
  String get id => 'yahoo_finance';

  @override
  Future<List<MarketSearchResult>> search(String query, {int limit = 8}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || limit <= 0) return const [];

    final uri = Uri.parse('$_base/v1/finance/search').replace(
      queryParameters: {
        'q': trimmed,
        'quotesCount': '$limit',
        'newsCount': '0',
        'listsCount': '0',
        'enableFuzzyQuery': 'false',
      },
    );

    final json = await _requestJson(uri);
    if (json == null) return const [];

    final results = <MarketSearchResult>[];
    for (final row in _SearchResponse.fromJson(json).quotes) {
      final symbol = row.symbol;
      final quoteType = row.quoteType;
      if (symbol == null ||
          quoteType == null ||
          !_supportedTypes.contains(quoteType)) {
        continue;
      }

      results.add(
        MarketSearchResult(
          symbol: symbol,
          name: row.longName ?? row.shortName ?? symbol,
          quoteType: quoteType,
          exchange: row.exchange,
          exchangeName: row.exchangeName,
          sector: row.sector,
          industry: row.industry,
          currencyCode: _currencyCode(row.currency),
        ),
      );
      if (results.length == limit) break;
    }
    return results;
  }

  /// Looks up an exact ticker that may be missing from the search index.
  Future<MarketSearchResult?> lookupSymbol(String symbol) async {
    final meta = await _chartMeta(symbol.trim());
    final ticker = meta?.symbol;
    final quoteType = meta?.instrumentType;
    if (meta == null ||
        ticker == null ||
        quoteType == null ||
        !_supportedTypes.contains(quoteType)) {
      return null;
    }

    return MarketSearchResult(
      symbol: ticker,
      name: meta.longName ?? meta.shortName ?? ticker,
      quoteType: quoteType,
      exchange: meta.exchangeName,
      exchangeName: meta.fullExchangeName,
      currencyCode: _currencyCode(meta.currency),
    );
  }

  @override
  Future<MarketQuote?> getQuote(String symbol) async {
    final ticker = symbol.trim();
    final meta = await _chartMeta(ticker);
    if (meta == null) return null;

    final rawCurrency = meta.currency;
    final timestamp = meta.regularMarketTime;
    final price = meta.regularMarketPrice;
    if (rawCurrency == null ||
        timestamp == null ||
        !_isRecent(timestamp) ||
        price == null ||
        !price.isFinite ||
        price <= 0) {
      return null;
    }

    final normalizedPrice = _isPence(rawCurrency)
        ? _pounds(price)
        : price.toDouble();
    if (normalizedPrice <= 0) return null;

    return MarketQuote(
      symbol: ticker,
      currencyCode: _currencyCode(rawCurrency),
      price: normalizedPrice,
    );
  }

  Future<_ChartMeta?> _chartMeta(String symbol) async {
    if (symbol.isEmpty) return null;

    final uri = Uri.parse(
      '$_base/v8/finance/chart/${Uri.encodeComponent(symbol)}',
    ).replace(queryParameters: {'range': '1d', 'interval': '1d'});

    final json = await _requestJson(uri);
    if (json == null) return null;

    final chart = _ChartResponse.fromJson(json).chart;
    if (chart == null || chart.error != null) return null;

    final meta = chart.firstResult?.meta;
    return meta?.symbol?.toUpperCase() == symbol.toUpperCase() ? meta : null;
  }

  Future<Map<String, dynamic>?> _requestJson(Uri uri) async {
    try {
      final res = await _client.get(uri, headers: _headers).timeout(_timeout);
      if (res.statusCode != 200) return null;

      final data = jsonDecode(utf8.decode(res.bodyBytes));
      return data is Map<String, dynamic> ? data : null;
    } catch (_) {
      return null;
    }
  }

  bool _isRecent(int timestamp) {
    final now = _now().millisecondsSinceEpoch ~/ 1000;
    return timestamp > 0 &&
        timestamp <= now &&
        timestamp >= now - _maxQuoteAge.inSeconds;
  }

  static bool _isPence(String currency) =>
      currency == 'GBp' || currency == 'GBX';

  static String? _currencyCode(String? currency) =>
      currency != null && _isPence(currency) ? 'GBP' : currency;

  static double _pounds(num price) {
    // Apply the factor before parsing the decimal as a double.
    final parts = price.toString().split('e');
    final exponent = parts.length == 1 ? 0 : int.parse(parts[1]);
    return double.parse('${parts[0]}e${exponent - 2}');
  }

  @override
  String? logoUrl(String symbol) {
    final ticker = symbol.trim().toUpperCase();
    if (ticker.isEmpty) return null;

    // Yahoo doesn't expose logos, so we use FMP's key-less logo-by-ticker image.
    return 'https://financialmodelingprep.com/image-stock/'
        '${Uri.encodeComponent(ticker)}.png';
  }

  @override
  bool get supportsPriceHistory => false;

  @override
  Future<List<MarketHistoricalPrice>> getPriceHistory(
    String symbol, {
    DateTime? from,
    DateTime? to,
  }) async {
    throw UnimplementedError('Price-history backfill is not implemented yet');
  }
}

@JsonSerializable(createToJson: false)
class _SearchResponse {
  const _SearchResponse(this.quotes);

  factory _SearchResponse.fromJson(Map<String, dynamic> json) =>
      _$SearchResponseFromJson(json);

  @JsonKey(fromJson: _readSearchQuotes)
  final List<_SearchQuote> quotes;
}

@JsonSerializable(createToJson: false)
class _SearchQuote {
  const _SearchQuote({
    this.symbol,
    this.quoteType,
    this.longName,
    this.shortName,
    this.exchange,
    this.exchangeName,
    this.sector,
    this.industry,
    this.currency,
  });

  factory _SearchQuote.fromJson(Map<String, dynamic> json) =>
      _$SearchQuoteFromJson(json);

  @JsonKey(fromJson: _trimmedText)
  final String? symbol;
  @JsonKey(fromJson: _trimmedText)
  final String? quoteType;
  @JsonKey(name: 'longname', fromJson: _trimmedText)
  final String? longName;
  @JsonKey(name: 'shortname', fromJson: _trimmedText)
  final String? shortName;
  @JsonKey(fromJson: _trimmedText)
  final String? exchange;
  @JsonKey(name: 'exchDisp', fromJson: _trimmedText)
  final String? exchangeName;
  @JsonKey(fromJson: _trimmedText)
  final String? sector;
  @JsonKey(fromJson: _trimmedText)
  final String? industry;
  @JsonKey(fromJson: _trimmedText)
  final String? currency;
}

@JsonSerializable(createToJson: false)
class _ChartResponse {
  const _ChartResponse(this.chart);

  factory _ChartResponse.fromJson(Map<String, dynamic> json) =>
      _$ChartResponseFromJson(json);

  @JsonKey(fromJson: _readChart)
  final _Chart? chart;
}

@JsonSerializable(createToJson: false)
class _Chart {
  const _Chart({this.error, this.firstResult});

  factory _Chart.fromJson(Map<String, dynamic> json) => _$ChartFromJson(json);

  final Object? error;
  @JsonKey(name: 'result', fromJson: _readFirstChartResult)
  final _ChartResult? firstResult;
}

@JsonSerializable(createToJson: false)
class _ChartResult {
  const _ChartResult(this.meta);

  factory _ChartResult.fromJson(Map<String, dynamic> json) =>
      _$ChartResultFromJson(json);

  @JsonKey(fromJson: _readChartMeta)
  final _ChartMeta? meta;
}

@JsonSerializable(createToJson: false)
class _ChartMeta {
  const _ChartMeta({
    this.symbol,
    this.instrumentType,
    this.longName,
    this.shortName,
    this.exchangeName,
    this.fullExchangeName,
    this.currency,
    this.regularMarketTime,
    this.regularMarketPrice,
  });

  factory _ChartMeta.fromJson(Map<String, dynamic> json) =>
      _$ChartMetaFromJson(json);

  @JsonKey(fromJson: _rawText)
  final String? symbol;
  @JsonKey(fromJson: _trimmedText)
  final String? instrumentType;
  @JsonKey(fromJson: _trimmedText)
  final String? longName;
  @JsonKey(fromJson: _trimmedText)
  final String? shortName;
  @JsonKey(fromJson: _trimmedText)
  final String? exchangeName;
  @JsonKey(fromJson: _trimmedText)
  final String? fullExchangeName;
  @JsonKey(fromJson: _trimmedText)
  final String? currency;
  @JsonKey(fromJson: _integer)
  final int? regularMarketTime;
  @JsonKey(fromJson: _number)
  final num? regularMarketPrice;
}

List<_SearchQuote> _readSearchQuotes(Object? value) => value is List
    ? value
          .whereType<Map<String, dynamic>>()
          .map(_SearchQuote.fromJson)
          .toList()
    : const [];

_Chart? _readChart(Object? value) =>
    value is Map<String, dynamic> ? _Chart.fromJson(value) : null;

_ChartResult? _readFirstChartResult(Object? value) {
  final first = value is List ? value.firstOrNull : null;
  return first is Map<String, dynamic> ? _ChartResult.fromJson(first) : null;
}

_ChartMeta? _readChartMeta(Object? value) =>
    value is Map<String, dynamic> ? _ChartMeta.fromJson(value) : null;

String? _rawText(Object? value) => value is String ? value : null;

String? _trimmedText(Object? value) {
  final text = _rawText(value)?.trim();
  return text != null && text.isNotEmpty ? text : null;
}

int? _integer(Object? value) => value is int ? value : null;

num? _number(Object? value) => value is num ? value : null;
