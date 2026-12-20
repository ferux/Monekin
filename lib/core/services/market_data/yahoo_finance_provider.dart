import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:monekin/core/services/market_data/market_data_provider.dart';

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
    final quotes = json?['quotes'];
    if (quotes is! List) return const [];

    final results = <MarketSearchResult>[];
    for (final raw in quotes) {
      if (raw is! Map<String, dynamic>) continue;

      final symbol = _text(raw['symbol']);
      final quoteType = _text(raw['quoteType']);
      if (symbol == null ||
          quoteType == null ||
          !_supportedTypes.contains(quoteType)) {
        continue;
      }

      results.add(
        MarketSearchResult(
          symbol: symbol,
          name: _text(raw['longname']) ?? _text(raw['shortname']) ?? symbol,
          quoteType: quoteType,
          exchange: _text(raw['exchange']),
          exchangeName: _text(raw['exchDisp']),
          sector: _text(raw['sector']),
          industry: _text(raw['industry']),
          currencyCode: _currencyCode(raw['currency']),
        ),
      );
      if (results.length == limit) break;
    }
    return results;
  }

  /// Looks up an exact ticker that may be missing from the search index.
  Future<MarketSearchResult?> lookupSymbol(String symbol) async {
    final meta = await _chartMeta(symbol.trim());
    if (meta == null) return null;

    final quoteType = _text(meta['instrumentType']);
    if (quoteType == null || !_supportedTypes.contains(quoteType)) return null;

    final ticker = meta['symbol'] as String;
    return MarketSearchResult(
      symbol: ticker,
      name: _text(meta['longName']) ?? _text(meta['shortName']) ?? ticker,
      quoteType: quoteType,
      exchange: _text(meta['exchangeName']),
      exchangeName: _text(meta['fullExchangeName']),
      currencyCode: _currencyCode(meta['currency']),
    );
  }

  @override
  Future<MarketQuote?> getQuote(String symbol) async {
    final ticker = symbol.trim();
    final meta = await _chartMeta(ticker);
    if (meta == null) return null;

    final rawCurrency = _text(meta['currency']);
    final timestamp = meta['regularMarketTime'];
    final price = meta['regularMarketPrice'];
    if (rawCurrency == null ||
        timestamp is! int ||
        !_isRecent(timestamp) ||
        price is! num ||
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

  Future<Map<String, dynamic>?> _chartMeta(String symbol) async {
    if (symbol.isEmpty) return null;

    final uri = Uri.parse(
      '$_base/v8/finance/chart/${Uri.encodeComponent(symbol)}',
    ).replace(queryParameters: {'range': '1d', 'interval': '1d'});

    final json = await _requestJson(uri);
    final chart = json?['chart'];
    if (chart is! Map<String, dynamic> || chart['error'] != null) return null;

    final results = chart['result'];
    if (results is! List || results.isEmpty) return null;
    final result = results.first;
    if (result is! Map<String, dynamic>) return null;

    final meta = result['meta'];
    if (meta is! Map<String, dynamic>) return null;
    final ticker = meta['symbol'];
    if (ticker is! String || ticker.toUpperCase() != symbol.toUpperCase()) {
      return null;
    }
    return meta;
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

  static String? _text(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool _isPence(String currency) =>
      currency == 'GBp' || currency == 'GBX';

  static String? _currencyCode(Object? raw) {
    final currency = _text(raw);
    return currency != null && _isPence(currency) ? 'GBP' : currency;
  }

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
