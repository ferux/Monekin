// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'moex_provider.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_IssResponse _$IssResponseFromJson(Map<String, dynamic> json) => _IssResponse(
  securities: _readTable(json['securities']),
  marketData: _readTable(json['marketdata']),
);

_IssTable _$IssTableFromJson(Map<String, dynamic> json) => _IssTable(
  columns: _readColumns(json['columns']),
  data: _readData(json['data']),
);

_IssRow _$IssRowFromJson(Map<String, dynamic> json) => _IssRow(
  securityId: _rawText(json['SECID']),
  boardId: _rawText(json['BOARDID']),
  shortName: _trimmedText(json['SHORTNAME']),
  name: _trimmedText(json['SECNAME']),
  latinName: _trimmedText(json['LATNAME']),
  isin: _trimmedText(json['ISIN']),
  currency: _trimmedText(json['CURRENCYID']),
  securityType: _rawText(json['SECTYPE']),
  previousPrice: _number(json['PREVPRICE']),
  previousDate: _rawText(json['PREVDATE']),
  lastPrice: _number(json['LAST']),
  currentPrice: _number(json['LCURRENTPRICE']),
  systemTime: _rawText(json['SYSTIME']),
);
