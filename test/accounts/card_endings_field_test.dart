import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/card_endings_field.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  Future<FormState> open(
    WidgetTester tester, {
    required CardEndingsDraft initial,
    ValueChanged<CardEndingsDraft>? onChanged,
  }) async {
    final formKey = GlobalKey<FormState>();
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Form(
              key: formKey,
              child: CardEndingsField(
                initial: initial,
                onChanged: onChanged ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    return formKey.currentState!;
  }

  final primary = find.byType(TextField).first;
  final last = find.byType(TextField).last;

  testWidgets(
    'keeps additional cards in order after removing and adding rows',
    (tester) async {
      CardEndingsDraft? draft;
      final strings = t.ferux_accounts;
      final form = await open(
        tester,
        initial: (primary: '0042', aliases: ['0007', '0100']),
        onChanged: (value) => draft = value,
      );

      expect(tester.widget<TextField>(primary).controller!.text, '0042');
      expect(tester.widget<TextField>(last).controller!.text, '0100');

      await tester.tap(find.byTooltip(strings.remove_card_ending).first);
      await tester.pump();
      expect(draft?.primary, '0042');
      expect(draft?.aliases, ['0100']);
      expect(tester.widget<TextField>(last).controller!.text, '0100');

      await tester.tap(find.text(strings.add_card_ending));
      await tester.pump();
      expect(form.validate(), isTrue);
      await tester.enterText(last, '0007');
      await tester.enterText(primary, '');
      expect(draft?.primary, isEmpty);
      expect(draft?.aliases, ['0100', '0007']);
      expect(form.validate(), isTrue);
    },
  );

  testWidgets('rejects duplicate and incomplete endings', (tester) async {
    final strings = t.ferux_accounts;
    final form = await open(
      tester,
      initial: (primary: '0042', aliases: ['0007', '']),
    );

    for (final duplicate in ['0042', '0007']) {
      await tester.enterText(last, duplicate);
      expect(form.validate(), isFalse);
      await tester.pump();
      expect(find.text(strings.duplicate_card_ending), findsOneWidget);
    }

    await tester.enterText(last, '001');
    expect(form.validate(), isFalse);
    await tester.pump();
    expect(find.text(strings.invalid_last_four), findsOneWidget);
  });

  testWidgets('rejects a pasted full-length number without truncating it', (
    tester,
  ) async {
    final form = await open(tester, initial: (primary: '0042', aliases: ['']));

    await tester.enterText(primary, '0' * 16);
    await tester.enterText(last, '0' * 16);
    expect(tester.widget<TextField>(primary).controller!.text, '0042');
    expect(tester.widget<TextField>(last).controller!.text, isEmpty);
    expect(form.validate(), isTrue);
  });
}
