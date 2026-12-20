import 'package:flutter/services.dart';

typedef TextImportRule = ({String name, String expression, bool enabled});
typedef ParsedPurchase = ({
  int amountMinor,
  String currency,
  String? cardLastFour,
  String? merchant,
  bool debit,
});

abstract final class TextImport {
  static const _channel = MethodChannel(
    'com.ferux.monekin/notification_diagnostics',
  );

  static Future<List<TextImportRule>> rules() async {
    final values = await _channel.invokeListMethod<Map>('textRules');
    return [
      for (final item in values!)
        (
          name: item['name'] as String,
          expression: item['expression'] as String,
          enabled: item['enabled'] as bool,
        ),
    ];
  }

  static Future<void> setRules(List<TextImportRule> rules) =>
      _channel.invokeMethod('setTextRules', [
        for (final rule in rules)
          {
            'name': rule.name,
            'expression': rule.expression,
            'enabled': rule.enabled,
          },
      ]);

  static Future<void> setClipboardEnabled(bool value) =>
      _channel.invokeMethod('setClipboardEnabled', value);

  static Future<ParsedPurchase?> checkClipboard() => _read('checkClipboard');

  static Future<ParsedPurchase?> parse(String text) => _read('parseText', text);

  static Future<ParsedPurchase?> test(String expression, String text) =>
      _read('testTextRule', {'expression': expression, 'text': text});

  static Future<ParsedPurchase?> _read(String method, [Object? args]) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      method,
      args,
    );
    if (result == null) return null;
    return (
      amountMinor: result['amountMinor'] as int,
      currency: result['currency'] as String,
      cardLastFour: result['cardLastFour'] as String?,
      merchant: result['merchant'] as String?,
      debit: result['debit'] as bool,
    );
  }
}
