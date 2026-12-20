import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/notifications/notification_diagnostics.dart';

void main() {
  testWidgets('reset uses the native channel only on Android devices', (
    tester,
  ) async {
    const channel = MethodChannel('com.ferux.monekin/notification_diagnostics');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await NotificationDiagnostics.reset();
      expect(calls, isEmpty);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await NotificationDiagnostics.reset();
      expect(calls, kIsWeb ? isEmpty : ['reset']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}
