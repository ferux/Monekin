import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/settings/pages/text_import_filters.page.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  test('the sample regex extracts all four fields in every locale', () async {
    for (final locale in AppLocale.values) {
      final strings = await locale.build();
      final example = filterExample(strings);
      final match = RegExp(example.expression).firstMatch(example.text);
      expect(match, isNotNull, reason: locale.name);
      expect(match!.namedGroup('amount'), '12.34');
      expect(match.namedGroup('currency'), 'EUR');
      expect(match.namedGroup('card'), '0042');
      expect(match.namedGroup('merchant'), strings.ferux_text.example_merchant);
    }
  });

  const channel = MethodChannel('com.ferux.monekin/notification_diagnostics');
  const example = 'Purchase 12.34 EUR card 0042 at Example Cafe';
  const priorRule = {
    'name': 'Prior format',
    'expression': r'Paid (?<amount>\d+) (?<currency>[A-Z]{3})',
    'enabled': true,
  };

  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<Object?> storedRules;
  late List<MethodCall> calls;

  setUp(() {
    storedRules = [];
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'textRules':
          return storedRules;
        case 'setTextRules':
          final submitted = call.arguments as List<Object?>;
          if (submitted.any((rule) => (rule as Map)['expression'] == '(')) {
            throw PlatformException(code: 'invalid_rule');
          }
          storedRules = submitted;
          return null;
        case 'testTextRule':
          final arguments = call.arguments as Map;
          if (arguments['expression'] == '(') {
            throw PlatformException(code: 'invalid_rule');
          }
          if (arguments['text'] != example) return null;
          expect(arguments['expression'], contains('(?<amount>'));
          return {
            'amountMinor': 1234,
            'currency': 'EUR',
            'cardLastFour': '0042',
            'merchant': 'Example Cafe',
            'debit': true,
          };
        default:
          fail('Unexpected method ${call.method}');
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Finder field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      TranslationProvider(
        child: const MaterialApp(home: TextImportFiltersPage()),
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

  testWidgets(
    'previews a sample and saves only the filter, in priority order',
    (tester) async {
      storedRules = [priorRule];
      final strings = t.ferux_text;
      await open(tester);
      await tap(tester, find.byTooltip(strings.add_filter));
      await tester.enterText(field(strings.filter_name), ' Cafe receipt ');
      await tap(tester, find.text(strings.use_example));
      final expression = tester
          .widget<TextField>(field(strings.expression))
          .controller!
          .text;

      await tap(tester, find.text(strings.test_filter));
      expect(find.text('12.34 EUR'), findsOneWidget);
      expect(
        find.text(t.ferux_diagnostics.card_ending(digits: '0042')),
        findsOneWidget,
      );
      expect(find.text('Example Cafe'), findsOneWidget);
      expect(storedRules, [priorRule]);

      await tap(tester, find.text(t.ui_actions.save));
      final createdRule = {
        'name': 'Cafe receipt',
        'expression': expression,
        'enabled': true,
      };
      expect(storedRules, [priorRule, createdRule]);

      final cafeRow = find.widgetWithText(ListTile, 'Cafe receipt');
      await tap(
        tester,
        find.descendant(of: cafeRow, matching: find.byType(Switch)),
      );
      expect(storedRules, [
        priorRule,
        {...createdRule, 'enabled': false},
      ]);

      await tap(tester, find.text('Cafe receipt'));
      expect(
        tester.widget<TextField>(field(strings.test_text)).controller!.text,
        isEmpty,
      );
      await tester.enterText(field(strings.filter_name), 'Coffee shop');
      await tap(tester, find.text(t.ui_actions.save));
      expect(storedRules, [
        priorRule,
        {...createdRule, 'name': 'Coffee shop', 'enabled': false},
      ]);

      await tap(tester, find.text('Coffee shop'));
      await tap(tester, find.text(t.ui_actions.delete));
      expect(find.text(strings.delete_filter), findsOneWidget);
      await tap(tester, find.text(t.ui_actions.delete).last);
      expect(storedRules, [priorRule]);
    },
  );

  testWidgets('distinguishes no match, invalid syntax, and the length limit', (
    tester,
  ) async {
    final strings = t.ferux_text;
    await open(tester);
    await tap(tester, find.byTooltip(strings.add_filter));
    await tester.enterText(field(strings.filter_name), 'Test rule');
    await tap(tester, find.text(strings.use_example));
    await tester.enterText(field(strings.test_text), 'Unrelated sample');
    await tap(tester, find.text(strings.test_filter));
    expect(find.text(strings.no_match), findsOneWidget);

    await tester.enterText(field(strings.expression), '(');
    await tap(tester, find.text(strings.test_filter));
    expect(find.text(strings.no_match), findsNothing);
    expect(find.text(strings.invalid_expression), findsOneWidget);
    await tap(tester, find.text(t.ui_actions.save));
    expect(find.text(strings.invalid_expression), findsOneWidget);
    expect(storedRules, isEmpty);

    calls.clear();
    await tester.enterText(field(strings.expression), 'a' * 513);
    await tap(tester, find.text(t.ui_actions.save));
    expect(find.text(strings.expression_too_long), findsOneWidget);
    expect(calls, isEmpty);
  });

  testWidgets('disables adding a filter when 20 rules already exist', (
    tester,
  ) async {
    storedRules = [
      for (var index = 0; index < 20; index++)
        {...priorRule, 'name': 'Rule $index'},
    ];
    await open(tester);

    final addButton = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.add),
    );
    expect(addButton.onPressed, isNull);
    expect(find.text(t.ferux_text.filters_limit), findsOneWidget);
  });
}
