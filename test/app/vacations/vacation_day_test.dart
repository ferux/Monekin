import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/home/widgets/vacation_mode_button.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/user-setting/default_transaction_values.service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/recurrency_data.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  final tags = TagService.instance;
  final vacations = VacationService.instance;
  final label = Tag(id: 'holiday', name: 'Holiday', color: '1565C0');
  final manual = Tag(id: 'food', name: 'Food', color: '817abc');
  final today = DateTime.now();
  DateTime day(int offset, [int hour = 0, int minute = 0, int second = 0]) =>
      DateTime(
        today.year,
        today.month,
        today.day + offset,
        hour,
        minute,
        second,
      );

  Future<TransactionFormController> openExpense() async {
    final controller = TransactionFormController(mode: TransactionType.expense)
      ..initialize();
    addTearDown(controller.dispose);
    await controller.waitForFormDefaults().timeout(const Duration(seconds: 3));
    return controller;
  }

  Future<void> waitFor(WidgetTester tester, Finder target) async {
    for (var attempt = 0; attempt < 50; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (target.evaluate().isNotEmpty) {
        await tester.pump(const Duration(milliseconds: 400));
        return;
      }
    }
    expect(target, findsWidgets);
  }

  testWidgets(
    'the vacation button and hub follow local midnight and resume, while a draft keeps its entry tag',
    (tester) async {
      final trip = (await tester.runAsync(() async {
        await tags.insertTag(label);
        await tags.insertTag(manual);
        await tags.setVacationTag(label);
        await DefaultTransactionValuesService.instance.updateValues(
          DefaultTransactionValues(tagIds: [manual.id]),
        );
        return vacations.createVacation(
          name: 'Trip',
          startDate: day(-1),
          endDate: day(0),
        );
      }))!;
      final form = (await tester.runAsync(openExpense))!;
      form.setDate(day(-10));
      expect(form.tags.map((tag) => tag.id), [manual.id, trip.id]);

      var now = day(-1, 23, 59, 59);
      final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            theme: ThemeData(
              colorScheme: scheme,
              extensions: [AppColors.fromColorScheme(scheme)],
            ),
            home: Scaffold(body: VacationModeButton(clock: () => now)),
          ),
        ),
      );
      await waitFor(tester, find.text(trip.name));
      expect(find.byTooltip(t.vacation.stop), findsNothing);
      await tester.tap(find.byTooltip(t.vacation.title));
      final paused = find.text(t.vacation.indefinite_paused(tag: label.name));
      await waitFor(tester, paused);
      expect(find.text(t.vacation.ongoing), findsOneWidget);

      now = day(0);
      await tester.pump(const Duration(seconds: 1));
      expect(paused, findsOneWidget);
      expect(find.text(t.vacation.ongoing), findsOneWidget);

      now = day(1);
      await tester.pump(day(1).difference(day(0)));
      expect(paused, findsNothing);
      expect(find.text(t.vacation.past), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text(label.name), findsOneWidget);
      expect(find.byTooltip(t.vacation.stop), findsOneWidget);
      expect(form.tags.map((tag) => tag.id), [manual.id, trip.id]);

      form.onTransactionTypeChanged(TransactionType.transfer);
      expect(form.tags.map((tag) => tag.id), [manual.id]);
      form.onTransactionTypeChanged(TransactionType.expense);
      form.setRecurrency(
        const RecurrencyData.infinite(intervalPeriod: Periodicity.month),
      );
      expect(form.tags.map((tag) => tag.id), [manual.id]);
      form.setRecurrency(const RecurrencyData.noRepeat());
      expect(form.tags.map((tag) => tag.id), [manual.id, trip.id]);

      // The form uses the actual entry day. Move the trip into the past for a
      // fresh form, keeping the already-open draft and its captured tag.
      await tester.runAsync(
        () => vacations.updateVacation(
          trip.id,
          name: trip.name,
          startDate: day(-2),
          endDate: day(-1),
        ),
      );
      await tester.runAsync(() => tags.setVacationTag(null));
      await waitFor(tester, find.byIcon(Icons.beach_access_rounded));
      expect(find.byType(InputChip), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now = day(-1, 12);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text(trip.name), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now = day(0, 12);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(InputChip), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final inactive = (await tester.runAsync(openExpense))!;
      expect(inactive.tags.map((tag) => tag.id), [manual.id]);
      await tester.runAsync(() => tags.enableRememberedVacationTag());
      final next = (await tester.runAsync(openExpense))!;
      expect(next.tags.map((tag) => tag.id), [manual.id, label.id]);
      expect(form.tags.map((tag) => tag.id), [manual.id, trip.id]);
    },
  );
}
