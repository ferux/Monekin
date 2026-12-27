import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Isolate tests that exercise the application services through their singletons.
void useIsolatedAppDatabase() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'Monekin',
      packageName: 'com.ferux.monekin',
      version: '11.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    directory = await Directory.systemTemp.createTemp('monekin-test-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return directory.path;
      }
      throw MissingPluginException();
    });
    expect((await getApplicationDocumentsDirectory()).path, directory.path);
    await UserSettingService.instance.initializeGlobalStateMap();
  });

  tearDownAll(() async {
    await AppDB.instance.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });
}
