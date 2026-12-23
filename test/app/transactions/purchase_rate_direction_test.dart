import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/settings/widgets/purchase_rate_selector.dart';
import 'package:monekin/app/transactions/widgets/purchase_rate.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'transaction_groups_test.dart' show expense, showBody, tile;

void main() {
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
    directory = await Directory.systemTemp.createTemp('purchase-rate-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return directory.path;
      }
      throw MissingPluginException();
    });
    await UserSettingService.instance.initializeGlobalStateMap();
  });

  tearDownAll(() async {
    await AppDB.instance.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  testWidgets(
    'a switch updates the ledger and detail rate and survives reload',
    (tester) async {
      final coffee = expense('Caffè Roma', 11)
        ..purchaseReceipt = PurchaseReceipt(
          amount: 10,
          currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
          estimatedCharge: false,
        );
      final settings = UserSettingService.instance;
      await showBody(
        tester,
        Column(
          children: [
            const PurchaseRateSelector(),
            tile(coffee),
            PurchaseRate(coffee),
          ],
        ),
        scale: 1.3,
      );

      Future<void> select(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.runAsync(
          () => AppDB.instance.customSelect('SELECT 1').get(),
        );
        await tester.pumpAndSettle();
      }

      expect(find.text('1 EUR = 1.10 USD'), findsNWidgets(2));
      await select('Indirect');
      expect(find.text('1 USD = 0.909091 EUR'), findsNWidgets(2));
      expect(find.text('10.00\u00a0EUR'), findsOneWidget);
      expect(coffee.value, -11);

      await tester.runAsync(settings.initializeGlobalStateMap);
      expect(
        settings.purchaseRateDirection.value,
        PurchaseRateDirection.indirect,
      );
      await select('Direct');
      expect(find.text('1 EUR = 1.10 USD'), findsNWidgets(2));
    },
  );

  test(
    'restoring a database without a direction restores direct display',
    () async {
      final settings = UserSettingService.instance;
      await settings.setPurchaseRateDirection(PurchaseRateDirection.indirect);
      await AppDB.instance.customStatement(
        "DELETE FROM ferux_settings WHERE key = 'purchaseRateDirection'",
      );

      await settings.initializeGlobalStateMap();
      expect(
        settings.purchaseRateDirection.value,
        PurchaseRateDirection.direct,
      );
    },
  );
}
