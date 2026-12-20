import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/settings/pages/notification_diagnostics.page.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  const channel = MethodChannel('com.ferux.monekin/notification_diagnostics');
  const package = 'test.local.bank';
  const masked = 'Purchase 123.12 USD';
  const original = 'Purchase 947.58 USD';
  const sample = {
    'id': 'example',
    'package': package,
    'time': 1782301711000,
    'fields': {'android.text': masked},
    'hasOriginal': true,
  };

  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Map<String, Object> state;
  late List<MethodCall> calls;
  late Future<int> Function() copyAll;

  setUp(() {
    state = {
      'access': false,
      'enabled': false,
      'selected': <String>[],
      'samples': <Object>[],
    };
    calls = [];
    copyAll = () async => (state['samples'] as List).length;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'snapshot':
          return state;
        case 'apps':
          return [
            {'package': package, 'label': 'Test Bank'},
            {'package': 'com.other', 'label': 'Other'},
          ];
        case 'setSelected':
          state['selected'] = call.arguments;
        case 'setEnabled':
          state['enabled'] = call.arguments;
        case 'setClipboardEnabled':
          state['clipboardEnabled'] = call.arguments;
        case 'parseText':
          return null;
        case 'clear':
          state['samples'] = <Object>[];
        case 'original':
          return {
            'fields': {'android.text': original},
            'amountMinor': 28304,
            'cardLastFour': '0042',
          };
        case 'copyAll':
          return copyAll();
        case 'copy':
        case 'openSettings':
          break;
        default:
          fail('Unexpected method ${call.method}');
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          scaffoldMessengerKey: snackbarKey,
          home: const NotificationDiagnosticsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  Future<void> sendChange(WidgetTester tester) async {
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('changed')),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  testWidgets('clipboard opt-in and manual paste need no notification access', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text(t.ferux_text.clipboard));
    expect(state['clipboardEnabled'], isTrue);
    expect(state['enabled'], isFalse);
    await tap(tester, find.text(t.ferux_text.paste));
    await tester.enterText(
      find.byType(TextField),
      'Example without a purchase',
    );
    await tap(tester, find.text(t.ferux_text.parse));
    expect(find.text(t.ferux_text.unrecognized), findsOneWidget);
    expect(
      calls.singleWhere((c) => c.method == 'parseText').arguments,
      'Example without a purchase',
    );
  });

  testWidgets('requires selected sources, Android access and explicit start', (
    tester,
  ) async {
    await open(tester);
    final toggle = find.byKey(const ValueKey('notification-capture'));
    await scrollTo(tester, find.text(t.ferux_diagnostics.apps));
    SwitchListTile capture() => tester.widget(toggle);
    expect(capture().onChanged, isNull);

    await tap(tester, find.text(t.ferux_diagnostics.apps));
    await tester.enterText(find.byType(TextField), 'BANK');
    await tester.pumpAndSettle();
    expect(find.text('Other'), findsNothing);
    await tap(tester, find.text('Test Bank'));
    await tap(tester, find.text(t.ui_actions.save));
    expect(state['selected'], [package]);
    expect(capture().onChanged, isNull);

    await tap(tester, find.text(t.ferux_diagnostics.access));
    expect(calls.any((call) => call.method == 'openSettings'), isTrue);
    state['access'] = true;
    await sendChange(tester);
    expect(capture().value, isFalse);
    await tap(tester, toggle);
    expect(state['enabled'], isTrue);

    state['samples'] = [sample];
    await sendChange(tester);
    expect(find.text(masked), findsOneWidget);
    await tap(tester, toggle);
    expect(state['enabled'], isFalse);
  });

  testWidgets('reveals only on request, hides on blur and copies by ID', (
    tester,
  ) async {
    state['samples'] = [sample];
    await open(tester);
    await scrollTo(tester, find.text(masked));
    await tap(tester, find.text(masked));
    expect(calls.any((call) => call.method == 'original'), isFalse);
    expect(find.text(original), findsNothing);

    await tap(tester, find.text(t.ferux_diagnostics.reveal));
    expect(find.text(original), findsOneWidget);
    expect(find.text(t.ferux_diagnostics.copy), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(find.text(original), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tap(tester, find.text(t.ferux_diagnostics.copy));
    expect(calls.singleWhere((c) => c.method == 'copy').arguments, 'example');
    expect(find.text(t.ferux_diagnostics.copied), findsOneWidget);
  });

  testWidgets('copies the masked archive with one request and keeps it', (
    tester,
  ) async {
    await open(tester);
    final copy = find.text(t.ferux_diagnostics.copy_all);
    expect(copy, findsNothing);

    state['samples'] = [
      sample,
      {...sample, 'id': 'second'},
    ];
    await sendChange(tester);
    await scrollTo(tester, copy);
    calls.clear();
    await tap(tester, copy);

    expect(calls.map((call) => call.method), ['copyAll', 'snapshot']);
    expect(calls.first.arguments, isNull);
    expect(find.text(t.ferux_diagnostics.copied_all(n: 2)), findsOneWidget);
    expect(state['samples'], hasLength(2));
  });

  testWidgets('keeps parsed money and card details behind Show original', (
    tester,
  ) async {
    state['samples'] = [
      {...sample, 'package': 'com.yandex.bank', 'kind': 'PURCHASE'},
    ];
    await open(tester);
    final title = find.text(t.ferux_diagnostics.purchase);
    await scrollTo(tester, title);
    await tap(tester, title);
    expect(find.text('283.04 RUB'), findsNothing);
    expect(find.textContaining('0042'), findsNothing);
    await tap(tester, find.text(t.ferux_diagnostics.reveal));
    expect(find.text('283.04 RUB'), findsOneWidget);
    expect(find.textContaining('0042'), findsOneWidget);
    await tap(tester, find.text(t.ferux_diagnostics.hide));
    expect(find.text('283.04 RUB'), findsNothing);
  });

  testWidgets('groups a matched transfer but keeps both examples accessible', (
    tester,
  ) async {
    final strings = t.ferux_diagnostics;
    state['samples'] = [
      {...sample, 'id': 'in', 'kind': 'CARD_IN', 'pairedWith': 'out'},
      {...sample, 'id': 'out', 'kind': 'SAVINGS_OUT'},
      {...sample, 'id': 'check', 'kind': 'DEBIT'},
    ];
    await open(tester);
    final pair = find.text(strings.internal_transfer);
    await scrollTo(tester, pair);
    expect(find.text(strings.debit), findsOneWidget);
    expect(find.text(strings.card_in), findsNothing);
    await tap(tester, pair);
    expect(find.text(strings.card_in), findsOneWidget);
    expect(find.text(strings.savings_out), findsOneWidget);

    await tap(tester, find.text(strings.savings_out));
    expect(find.text(strings.masked), findsOneWidget);
    await tap(tester, find.text(t.ui_actions.close));
    await tap(tester, find.text(strings.copy_all));
    expect(find.text(strings.copied_all(n: 3)), findsOneWidget);
  });

  testWidgets('shows both legs separately as soon as either original is gone', (
    tester,
  ) async {
    final strings = t.ferux_diagnostics;
    await open(tester);
    for (final (incoming, outgoing) in [
      (true, false),
      (false, true),
      (false, false),
    ]) {
      state['samples'] = [
        {
          ...sample,
          'id': 'in',
          'kind': 'CARD_IN',
          'pairedWith': 'out',
          'hasOriginal': incoming,
        },
        {
          ...sample,
          'id': 'out',
          'kind': 'SAVINGS_OUT',
          'hasOriginal': outgoing,
        },
      ];
      await sendChange(tester);
      await scrollTo(tester, find.text(strings.card_in));
      expect(find.text(strings.internal_transfer), findsNothing);
      expect(find.text(strings.savings_out), findsOneWidget);
    }
  });

  testWidgets('reports when the last sample expires before copying', (
    tester,
  ) async {
    state['samples'] = [sample];
    await open(tester);
    final copy = find.text(t.ferux_diagnostics.copy_all);
    await scrollTo(tester, copy);
    state['samples'] = <Object>[];
    await tap(tester, copy);
    expect(find.text(t.ferux_diagnostics.no_samples), findsOneWidget);
    expect(copy, findsNothing);
  });

  testWidgets('offers individual copy for an oversized archive', (
    tester,
  ) async {
    state['samples'] = [sample];
    copyAll = () async => throw PlatformException(code: 'clipboard_too_large');
    await open(tester);
    final copy = find.text(t.ferux_diagnostics.copy_all);
    await scrollTo(tester, copy);
    await tap(tester, copy);
    expect(find.text(t.ferux_diagnostics.too_large), findsOneWidget);
    expect(copy, findsOneWidget);
  });

  testWidgets('clears samples only after confirmation', (tester) async {
    state['samples'] = [sample];
    await open(tester);
    final clear = find.byTooltip(t.ferux_diagnostics.clear_title);
    await tap(tester, clear);
    await tap(tester, find.text(t.ui_actions.cancel));
    await scrollTo(tester, find.text(masked));
    expect(find.text(masked), findsOneWidget);
    await tap(tester, clear);
    await tap(tester, find.text(t.ui_actions.delete));
    expect(state['samples'], isEmpty);
    await scrollTo(tester, find.text(t.ferux_diagnostics.setup));
    expect(find.text(t.ferux_diagnostics.setup), findsOneWidget);
  });
}
