import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/settings/widgets/purchase_rate_selector.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_dual_leg_amount_section.dart';
import 'package:monekin/app/transactions/widgets/transaction_rate.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction_exchange.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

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
    'the transfer editor follows actual amounts and account reversal',
    (tester) async {
      final account = expense('Wallet', 1).account;
      final euro = Currency(code: 'EUR', name: 'Euro', symbol: '€');
      final other = Account.fromDB(
        account.copyWith(id: 'euro', currencyId: 'EUR'),
        euro,
      );
      final form = TransactionFormController()
        ..transactionType = TransactionType.transfer
        ..fromAccount = account
        ..transferAccount = other
        ..setCustomTransferAmounts(true)
        ..applyTransferSourceAmount(100)
        ..applyTransferDestinationAmount(90, defaultDestinationAmount: 100);
      addTearDown(form.dispose);
      await showBody(
        tester,
        ChangeNotifierProvider.value(
          value: form,
          child: const TransactionFormDualLegAmountSection(),
        ),
      );
      expect(find.text('1 USD = 0.90 EUR'), findsOneWidget);
      form.toggleDualLegFlowDirection();
      form.applyTransferDestinationAmount(110, defaultDestinationAmount: 100);
      await tester.pumpAndSettle();
      expect(find.text('1 EUR = 1.10 USD'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('private mode hides amounts and rates on the first frame', (
    tester,
  ) async {
    final privacy = PrivateModeService.instance;
    privacy.setPrivateMode(true);
    addTearDown(() => privacy.setPrivateMode(false));
    final payment = expense('Cafe', 11)
      ..purchaseReceipt = PurchaseReceipt(
        amount: 10,
        currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
        estimatedCharge: false,
      );

    await tester.pumpWidget(
      MaterialApp(home: TransactionRate(payment.exchange!)),
    );
    final rate = find.text('1 EUR = 1.10 USD');
    expect(
      find.ancestor(of: rate, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: rate, matching: find.byType(ExcludeSemantics)),
      findsWidgets,
    );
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
      final euro = coffee.purchaseReceipt!.currency;
      final transfer = MoneyTransaction(
        id: 'transfer',
        type: TransactionType.transfer,
        title: 'Between accounts',
        date: coffee.date,
        value: 100,
        valueInDestiny: 90,
        account: coffee.account,
        accountCurrency: coffee.account.currency,
        receivingAccount: coffee.account.copyWith(id: 'eu', currencyId: 'EUR'),
        receivingAccountCurrency: euro,
        currentValueInPreferredCurrency: 123,
        isHidden: false,
        tags: const [],
      );
      await showBody(
        tester,
        Column(
          children: [
            const PurchaseRateSelector(),
            tile(coffee),
            TransactionRate(coffee.exchange!),
            tile(transfer),
            TransactionRate(transfer.exchange!),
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
      expect(find.text('1 USD = 0.90 EUR'), findsNWidgets(2));
      await select('Indirect');
      expect(find.text('1 EUR = 1.111111 USD'), findsNWidgets(2));
      expect(find.text('90.00\u00a0EUR'), findsOneWidget);
      expect(find.text('1 USD = 0.909091 EUR'), findsNWidgets(2));
      expect(find.text('10.00\u00a0EUR'), findsOneWidget);
      expect(coffee.value, -11);

      await tester.runAsync(settings.initializeGlobalStateMap);
      expect(
        settings.exchangeRateDirection.value,
        ExchangeRateDirection.indirect,
      );
      await select('Direct');
      expect(find.text('1 EUR = 1.10 USD'), findsNWidgets(2));
    },
  );

  test(
    'restoring a database without a direction restores direct display',
    () async {
      final settings = UserSettingService.instance;
      await settings.setExchangeRateDirection(ExchangeRateDirection.indirect);
      await AppDB.instance.customStatement(
        "DELETE FROM ferux_settings WHERE key = 'purchaseRateDirection'",
      );

      await settings.initializeGlobalStateMap();
      expect(
        settings.exchangeRateDirection.value,
        ExchangeRateDirection.direct,
      );
    },
  );
}
