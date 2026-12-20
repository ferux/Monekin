import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef NotificationSource = ({String package, String label});

enum PaymentKind {
  purchase('PURCHASE'),
  textPurchase('TEXT_PURCHASE'),
  debit('DEBIT'),
  savingsOut('SAVINGS_OUT'),
  cardIn('CARD_IN');

  const PaymentKind(this.code);
  final String code;
}

typedef NotificationOriginal = ({
  Map<String, String> fields,
  String currency,
  String? merchant,
  int? amountMinor,
  String? cardLastFour,
  String? savingsName,
});

typedef NotificationSample = ({
  String id,
  String package,
  DateTime time,
  Map<String, String> fields,
  bool hasOriginal,
  PaymentKind? kind,
  String? pairedWith,
});

typedef DiagnosticsSnapshot = ({
  bool access,
  bool enabled,
  bool clipboardEnabled,
  List<String> selected,
  List<NotificationSample> samples,
});

/// Only masked fields cross the channel by default. Android prepares clipboard
/// data from its masked archive so no original can be passed back for copying.
abstract final class NotificationDiagnostics {
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static const _channel = MethodChannel(
    'com.ferux.monekin/notification_diagnostics',
  );

  static void onChanged(Future<void> Function()? refresh) {
    _channel.setMethodCallHandler(
      refresh == null
          ? null
          : (call) async {
              if (call.method == 'changed') await refresh();
            },
    );
  }

  static Future<DiagnosticsSnapshot> snapshot() async {
    final data = (await _channel.invokeMapMethod<String, Object?>('snapshot'))!;
    final samples = (data['samples'] as List).cast<Map>();

    return (
      access: data['access'] as bool,
      enabled: data['enabled'] as bool,
      clipboardEnabled: data['clipboardEnabled'] == true,
      selected: (data['selected'] as List).cast<String>(),
      samples: [
        for (final sample in samples)
          (
            id: sample['id'] as String,
            package: sample['package'] as String,
            time: DateTime.fromMillisecondsSinceEpoch(sample['time'] as int),
            fields: (sample['fields'] as Map).cast<String, String>(),
            hasOriginal: sample['hasOriginal'] as bool,
            kind: PaymentKind.values
                .where((kind) => kind.code == sample['kind'])
                .firstOrNull,
            pairedWith: sample['pairedWith'] as String?,
          ),
      ],
    );
  }

  static Future<List<NotificationSource>> apps() async {
    final apps = (await _channel.invokeListMethod<Map>('apps'))!;
    return [
      for (final app in apps)
        (package: app['package'] as String, label: app['label'] as String),
    ];
  }

  static Future<void> openSettings() => _channel.invokeMethod('openSettings');

  static Future<void> setSelected(List<String> packages) =>
      _channel.invokeMethod('setSelected', packages);

  static Future<void> setEnabled(bool value) =>
      _channel.invokeMethod('setEnabled', value);

  static Future<void> clear() => _channel.invokeMethod('clear');

  static Future<void> reset() async {
    if (isSupported) await _channel.invokeMethod<void>('reset');
  }

  static Future<NotificationOriginal?> original(String id) async {
    final data = await _channel.invokeMapMethod<String, Object?>(
      'original',
      id,
    );
    if (data == null) return null;

    return (
      fields: (data['fields'] as Map).cast<String, String>(),
      currency: data['currency'] as String? ?? 'RUB',
      merchant: data['merchant'] as String?,
      amountMinor: data['amountMinor'] as int?,
      cardLastFour: data['cardLastFour'] as String?,
      savingsName: data['savingsName'] as String?,
    );
  }

  static Future<void> copy(String id) => _channel.invokeMethod('copy', id);

  static Future<int> copyAll() async =>
      (await _channel.invokeMethod<int>('copyAll'))!;
}
