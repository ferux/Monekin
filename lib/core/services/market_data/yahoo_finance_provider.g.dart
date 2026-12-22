// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'yahoo_finance_provider.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_SearchResponse _$SearchResponseFromJson(Map<String, dynamic> json) =>
    _SearchResponse(_readSearchQuotes(json['quotes']));

_SearchQuote _$SearchQuoteFromJson(Map<String, dynamic> json) => _SearchQuote(
  symbol: _trimmedText(json['symbol']),
  quoteType: _trimmedText(json['quoteType']),
  longName: _trimmedText(json['longname']),
  shortName: _trimmedText(json['shortname']),
  exchange: _trimmedText(json['exchange']),
  exchangeName: _trimmedText(json['exchDisp']),
  sector: _trimmedText(json['sector']),
  industry: _trimmedText(json['industry']),
  currency: _trimmedText(json['currency']),
);

_ChartResponse _$ChartResponseFromJson(Map<String, dynamic> json) =>
    _ChartResponse(_readChart(json['chart']));

_Chart _$ChartFromJson(Map<String, dynamic> json) => _Chart(
  error: json['error'],
  firstResult: _readFirstChartResult(json['result']),
);

_ChartResult _$ChartResultFromJson(Map<String, dynamic> json) =>
    _ChartResult(_readChartMeta(json['meta']));

_ChartMeta _$ChartMetaFromJson(Map<String, dynamic> json) => _ChartMeta(
  symbol: _rawText(json['symbol']),
  instrumentType: _trimmedText(json['instrumentType']),
  longName: _trimmedText(json['longName']),
  shortName: _trimmedText(json['shortName']),
  exchangeName: _trimmedText(json['exchangeName']),
  fullExchangeName: _trimmedText(json['fullExchangeName']),
  currency: _trimmedText(json['currency']),
  regularMarketTime: _integer(json['regularMarketTime']),
  regularMarketPrice: _number(json['regularMarketPrice']),
);
