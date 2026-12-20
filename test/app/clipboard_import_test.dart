import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/form/clipboard_import_listener.dart';
import 'package:monekin/app/transactions/form/purchase_banner.dart';
import 'package:monekin/app/transactions/form/text_import_prompt.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  const purchase = (
    amountMinor: 7305,
    merchant: 'Example shop',
    cardLastFour: '0042',
    currency: 'RUB',
    debit: false,
  );
  const channel = MethodChannel('com.ferux.monekin/notification_diagnostics');

  testWidgets('checks after unlocking and on return but not in private mode', (
    tester,
  ) async {
    final binding = tester.binding;
    final lock = AppLockService.instance.isLocked;
    final private = PrivateModeService.instance;
    var requests = 0;
    final offers = <ParsedPurchase>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'checkClipboard');
      requests++;
      if (requests > 1) return null;
      return {
        'amountMinor': purchase.amountMinor,
        'merchant': purchase.merchant,
        'cardLastFour': purchase.cardLastFour,
        'currency': purchase.currency,
        'debit': purchase.debit,
      };
    });
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    lock.value = true;
    final listener = ClipboardImportListener(
      (value) async => offers.add(value),
    );
    addTearDown(() {
      listener.dispose();
      lock.value = false;
      private.setPrivateMode(false);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpAndSettle();
    expect(requests, 0);
    lock.value = false;
    await tester.pumpAndSettle();
    expect(offers, [purchase]);

    Future<void> backgroundAndReturn() async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    await backgroundAndReturn();
    expect(requests, 2);
    expect(offers, [purchase]);
    private.setPrivateMode(true);
    await backgroundAndReturn();
    expect(requests, 2);
  });

  Account card(String name, String primary, List<String> aliases) => Account(
    id: name,
    name: name,
    iniValue: 0,
    date: DateTime(2026),
    type: AccountType.money,
    displayOrder: 0,
    iconId: 'wallet',
    isCard: true,
    cardLastFour: primary,
    cardAliases: aliases,
    currency: Currency(name: 'Ruble', code: 'RUB', symbol: '₽'),
  );

  final amount = find.text('73.05 RUB');

  Future<GlobalKey<PurchaseBannerHostState>> open(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    bool reduced = false,
    VoidCallback? onTap,
    Future<void> Function(BuildContext, ParsedPurchase)? onAdd,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final key = GlobalKey<PurchaseBannerHostState>();
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 32),
              disableAnimations: reduced,
            ),
            child: Stack(
              children: [
                Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: onTap,
                      child: const Text('Content'),
                    ),
                  ),
                ),
                PurchaseBannerHost(key: key, onAdd: onAdd ?? (_, _) async {}),
              ],
            ),
          ),
        ),
      ),
    );
    key.currentState!.show(purchase);
    await tester.pump();
    return key;
  }

  testWidgets(
    'slides in at the top, leaves content usable and expires after ten seconds',
    (tester) async {
      var taps = 0;
      await open(tester, onTap: () => taps++);
      await tester.pump(const Duration(milliseconds: 60));
      final entering = tester.getTopLeft(amount).dy;
      await tester.pump(const Duration(milliseconds: 240));
      final top = tester.getTopLeft(amount).dy;
      expect(entering, lessThan(top));
      expect(top, inInclusiveRange(32, 90));
      expect(find.text('Example shop'), findsOneWidget);
      expect(find.textContaining('0042'), findsOneWidget);
      await tester.tap(find.text('Content'));
      await tester.pump(const Duration(seconds: 9));
      expect(taps, 1);
      expect(amount, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(amount, findsNothing);
    },
  );

  testWidgets('replaces an offer, supports close and upward swipe', (
    tester,
  ) async {
    final key = await open(tester);
    await tester.pump(const Duration(seconds: 8));
    key.currentState!.show((
      amountMinor: 1200,
      currency: 'EUR',
      cardLastFour: null,
      debit: true,
      merchant: null,
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(amount, findsNothing);
    expect(find.text('12.00 EUR'), findsOneWidget);
    await tester.tap(find.byTooltip(t.ui_actions.close));
    await tester.pumpAndSettle();
    expect(find.text('12.00 EUR'), findsNothing);

    key.currentState!.show(purchase);
    await tester.pumpAndSettle();
    await tester.drag(amount, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(amount, findsNothing);
  });

  testWidgets('centres on a wide screen and honours reduced motion', (
    tester,
  ) async {
    final offered = <ParsedPurchase>[];
    await open(
      tester,
      size: const Size(1000, 780),
      reduced: true,
      onAdd: (_, value) async => offered.add(value),
    );
    final rect = tester.getRect(find.byType(Dismissible));
    expect(rect.width, lessThanOrEqualTo(480));
    expect(rect.center.dx, 500);
    expect(tester.getTopLeft(amount).dy, greaterThan(32));
    await tester.tap(find.text(t.ui_actions.add));
    await tester.pumpAndSettle();
    expect(offered, [purchase]);
    expect(amount, findsNothing);
  });

  testWidgets('hides when the user turns on private mode', (tester) async {
    await open(tester);
    await tester.pumpAndSettle();
    expect(amount, findsOneWidget);
    PrivateModeService.instance.setPrivateMode(true);
    addTearDown(() => PrivateModeService.instance.setPrivateMode(false));
    await tester.pumpAndSettle();
    expect(amount, findsNothing);
  });

  testWidgets(
    'a virtual card selects its only account, a collision requires a choice',
    (tester) async {
      final first = card('Bank A', '1111', ['0007', '0042']);
      final second = card('Bank B', '0042', []);
      final other = card('Bank C', '2222', []);
      final key = await open(tester);
      final context = key.currentContext!;
      expect(first.matchesSearch('0042'), isTrue);
      expect(
        await selectPurchaseAccount(context, [first, other], '0042'),
        first,
      );
      final pending = selectPurchaseAccount(context, [
        first,
        second,
        other,
      ], '0042');
      await tester.pumpAndSettle();
      expect(find.text(first.label()), findsOneWidget);
      expect(find.text(second.label()), findsOneWidget);
      expect(find.text(other.label()), findsNothing);
      await tester.tap(find.text(second.label()));
      await tester.pumpAndSettle();
      expect(await pending, second);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
