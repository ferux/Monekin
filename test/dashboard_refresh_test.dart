import 'dart:async';
import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/home/widgets/dashboard_account_list.dart';
import 'package:monekin/app/home/widgets/dashboard_balance_chart.dart';
import 'package:monekin/app/home/widgets/dashboard_balance_scope.dart';
import 'package:monekin/app/home/widgets/vacation_mode_button.dart';
import 'package:monekin/app/layout/page_switcher.dart';
import 'package:monekin/app/stats/widgets/movements_distribution/pie_chart_by_categories.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/vacations/vacations.page.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/default_transaction_values.service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/date-utils/date_period.dart';
import 'package:monekin/core/models/date-utils/date_period_state.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/recurrency_data.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/card_with_header.dart';
import 'package:monekin/core/presentation/widgets/evolution_charts/evolution_card.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/widgets/expanding_segmented_tabs.dart';
import 'package:monekin/core/presentation/widgets/page_refresh.dart';
import 'package:monekin/core/routes/destinations.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;
  final db = AppDB.instance;

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'Monekin',
      packageName: 'com.monekin.app',
      version: '10.3.0',
      buildNumber: '1003000',
      buildSignature: '',
    );

    directory = await Directory.systemTemp.createTemp('monekin-refresh-test-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return directory.path;
      }
      throw MissingPluginException('Unexpected path request: ${call.method}');
    });
    // Verify isolation before opening any production singleton.
    expect((await getApplicationDocumentsDirectory()).path, directory.path);
    await db.customSelect('SELECT 1').get();
    await UserSettingService.instance.setItem(
      SettingKey.preferredCurrency,
      'EUR',
    );
    await UserSettingService.instance.initializeGlobalStateMap();
    for (final (id, initial) in [('refresh-account', 100.0), ('other', 0.0)]) {
      await db
          .into(db.accounts)
          .insert(
            AccountInDB(
              id: id,
              name: id,
              groupName: 'Group',
              iniValue: initial,
              date: DateTime.now().subtract(const Duration(days: 10)),
              type: AccountType.money,
              trackingMode: AccountTrackingMode.transactions,
              isSaving: false,
              iconId: 'wallet',
              displayOrder: 0,
              currencyId: 'EUR',
            ),
          );
    }
  });

  tearDownAll(() async {
    await db.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    for (final name in ['database.db', 'database.db-wal', 'database.db-shm']) {
      final file = File('${directory.path}${Platform.pathSeparator}$name');
      if (await file.exists()) await file.delete();
    }
    await directory.delete();
    appStateData.clear();
    appStateSettings.clear();
  });

  Future<void> waitUntil(WidgetTester tester, bool Function() condition) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (condition()) return;
      final error = tester.takeException();
      if (error != null) fail('$error');
    }
    fail('Dashboard did not deliver refreshed data');
  }

  Future<void> pumpTabs(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          scaffoldMessengerKey: snackbarKey,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [AppColors.fromColorScheme(scheme)],
          ),
          home: PageSwitcher(key: tabsPageKey),
        ),
      ),
    );
  }

  testWidgets('phone navigation moves the page and keeps the bar in place', (
    tester,
  ) async {
    await pumpTabs(tester, const Size(400, 850));
    final bar = find.byType(NavigationBar);
    final barOrigin = tester.getTopLeft(bar);
    final more = find.byKey(settingsPageKey);
    await tester.tap(
      find.descendant(of: bar, matching: find.text(t.more.title)),
    );
    await tester.pump();
    final start = tester.getTopLeft(more).dx;

    await tester.pump(const Duration(milliseconds: 80));
    final intermediate = tester.getTopLeft(more).dx;
    expect(tester.getTopLeft(bar), barOrigin);
    await tester.pump(const Duration(milliseconds: 300));
    expect(intermediate, lessThan(start));
    expect(intermediate, greaterThan(tester.getTopLeft(more).dx));

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'refresh replaces cached queries and preserves page selections',
    (tester) async {
      final historical = DatePeriod.customRange(DateTime(2020), DateTime(2021));
      appStateData[AppDataKey.lastDashboardDatePeriod] = historical
          .toJsonString();
      await pumpTabs(tester, const Size(1400, 1000));
      await waitUntil(tester, () {
        final cards = find.byType(EvolutionCard);
        return cards.evaluate().isNotEmpty &&
            !tester.widget<EvolutionCard>(cards).loading &&
            find.byType(ExpansionTile).evaluate().isNotEmpty;
      });
      final before = tester.widget<EvolutionCard>(find.byType(EvolutionCard));
      final chartBefore = tester.widget<DashboardBalanceChart>(
        find.byType(DashboardBalanceChart),
      );
      expect(before.finalValue, 100);
      expect(before.currentPeriod.customDateRange, historical.customDateRange);

      // Other tabs keep loading indicators running, so pumpAndSettle never ends.
      tabsPageKey.currentState!.changePage(AppMenuDestinationsID.budgets);
      await tester.pump(const Duration(milliseconds: 400));
      tabsPageKey.currentState!.changePage(AppMenuDestinationsID.dashboard);
      await tester.pump(const Duration(milliseconds: 400));

      final categories = find.byType(PieChartByCategories);
      final income = find.descendant(
        of: categories,
        matching: find.text(t.transaction.types.income(n: 1)),
      );
      await waitUntil(tester, () => income.evaluate().isNotEmpty);
      await tester.ensureVisible(income);
      await tester.tap(income);
      await tester.pump();
      final group = find.byType(ExpansionTile);
      await tester.ensureVisible(group);
      await tester.tap(find.text('Group'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() async {
        final categories = await db.select(db.categories).get();
        await db
            .into(db.transactions)
            .insert(
              TransactionInDB(
                id: 'later-income',
                accountID: 'refresh-account',
                categoryID: categories.first.id,
                date: DateTime.now(),
                value: 25,
                type: TransactionType.income,
                isHidden: false,
              ),
            );
      });
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(
        tester.widget<EvolutionCard>(find.byType(EvolutionCard)).finalValue,
        125,
      );

      // Keyboard refresh works away from the top without losing scroll context.
      final scroll = tester
          .widget<SingleChildScrollView>(
            find
                .descendant(
                  of: find.byType(PageRefresh),
                  matching: find.byType(SingleChildScrollView),
                )
                .first,
          )
          .controller!;
      final offset = scroll.offset;
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await waitUntil(
        tester,
        () =>
            tester
                    .widget<EvolutionCard>(find.byType(EvolutionCard))
                    .finalValue ==
                125 &&
            find.byType(RefreshProgressIndicator).evaluate().isEmpty,
      );

      final after = tester.widget<EvolutionCard>(find.byType(EvolutionCard));
      final chartAfter = tester.widget<DashboardBalanceChart>(
        find.byType(DashboardBalanceChart),
      );
      expect(chartAfter.key, isNot(chartBefore.key));
      expect(after.currentPeriod.customDateRange, historical.customDateRange);
      expect(after.changeValue, before.changeValue);
      expect(scroll.offset, closeTo(offset, 1));
      final tabs = tester.widget<ExpandingSegmentedTabs<TransactionType>>(
        find.descendant(
          of: categories,
          matching: find.byType(ExpandingSegmentedTabs<TransactionType>),
        ),
      );
      expect(tabs.selected, TransactionType.income);
      await tester.ensureVisible(group);
      expect(find.text('refresh-account'), findsOneWidget);
      final maxPeriod = find.text(t.home.date_ranges.max);
      await tester.ensureVisible(maxPeriod);
      await tester.tap(maxPeriod);
      final line = find.descendant(
        of: find.byType(DashboardBalanceChart),
        matching: find.byType(LineChart),
      );
      await waitUntil(tester, () {
        return line.evaluate().isNotEmpty &&
            tester
                    .widget<LineChart>(line)
                    .data
                    .lineBarsData
                    .single
                    .spots
                    .last
                    .y ==
                125;
      });
      final previousEnd = tester
          .widget<LineChart>(line)
          .data
          .lineBarsData
          .single
          .spots
          .last
          .x;
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await waitUntil(tester, () {
        return line.evaluate().isNotEmpty &&
            tester
                    .widget<LineChart>(line)
                    .data
                    .lineBarsData
                    .single
                    .spots
                    .last
                    .x >
                previousEnd &&
            find.byType(RefreshProgressIndicator).evaluate().isEmpty;
      });
      expect(
        tester.widget<LineChart>(line).data.lineBarsData.single.spots.last.y,
        125,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  Future<void> pumpAccountDashboard(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final extras = ['Daily', 'Reserve', 'Travel'];
    await tester.runAsync(() async {
      for (final (index, name) in extras.indexed) {
        await db
            .into(db.accounts)
            .insert(
              AccountInDB(
                id: name,
                name: name,
                iniValue: name == 'Travel' ? 42 : 0,
                date: DateTime(2020),
                type: AccountType.money,
                trackingMode: AccountTrackingMode.transactions,
                isSaving: false,
                iconId: 'wallet',
                displayOrder: index + 1,
                currencyId: 'EUR',
              ),
            );
      }
    });
    addTearDown(
      () => (db.delete(
        db.accounts,
      )..where((account) => account.id.isIn(extras))).go(),
    );

    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [AppColors.fromColorScheme(scheme)],
          ),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: DashboardAccountList(dateRangeService: DatePeriodState()),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('account rows and footer animate in both directions', (
    tester,
  ) async {
    await pumpAccountDashboard(tester);
    final seeAll = find.text(t.ui_actions.see_all_count(n: 5));
    final showLess = find.text(t.ui_actions.show_less);
    final footer = find.byType(CardFooterWithSingleButton);
    final chevron = find.descendant(
      of: footer,
      matching: find.byType(RotationTransition),
    );
    final groupAccount = find.text('refresh-account');
    final extraAccount = find.text('Travel');
    double footerY() => tester.getTopLeft(footer).dy;
    double turns() => tester.widget<RotationTransition>(chevron).turns.value;

    await waitUntil(tester, () => seeAll.evaluate().isNotEmpty);
    expect(find.text('Reserve'), findsOneWidget);
    expect(extraAccount, findsNothing);
    await tester.tap(find.text('Group'));
    await tester.pumpAndSettle();
    final groupAccountPosition = tester.getTopLeft(groupAccount);
    final collapsedY = footerY();

    await tester.tap(seeAll);
    await tester.pump();
    expect(footerY(), collapsedY);
    await tester.pump(const Duration(milliseconds: 80));
    final openingY = footerY();
    expect(openingY, greaterThan(collapsedY));
    expect(turns(), allOf(greaterThan(0), lessThan(0.5)));
    expect(tester.getTopLeft(groupAccount), groupAccountPosition);

    await tester.pumpAndSettle();
    final expandedY = footerY();
    final extraAccountElement = tester.element(extraAccount);
    expect(expandedY, greaterThan(openingY));
    expect(turns(), 0.5);
    expect(navigatorKey.currentState!.canPop(), isFalse);

    await tester.tap(showLess);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final closingY = footerY();
    final closingTurns = turns();
    expect(closingY, allOf(greaterThan(collapsedY), lessThan(expandedY)));
    expect(closingTurns, allOf(greaterThan(0), lessThan(0.5)));
    expect(tester.element(extraAccount), same(extraAccountElement));

    await tester.tap(seeAll);
    await tester.pump();
    expect(footerY(), closeTo(closingY, 0.01));
    expect(turns(), closeTo(closingTurns, 0.0001));
    await tester.pump(const Duration(milliseconds: 40));
    expect(footerY(), greaterThan(closingY));
    expect(tester.element(extraAccount), same(extraAccountElement));
    await tester.pumpAndSettle();

    await tester.tap(showLess);
    await tester.pumpAndSettle();
    expect(extraAccount, findsNothing);
    expect(seeAll, findsOneWidget);
    expect(footerY(), collapsedY);
    expect(turns(), 0);
    expect(tester.getTopLeft(groupAccount), groupAccountPosition);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('revealed balances are accurate from their first visible frame', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await pumpAccountDashboard(tester);
    final seeAll = find.text(t.ui_actions.see_all_count(n: 5));
    await waitUntil(tester, () => seeAll.evaluate().isNotEmpty);

    Finder amountFor(String name) => find.descendant(
      of: find.widgetWithText(ListTile, name),
      matching: find.byType(CurrencyDisplayer),
    );

    await tester.tap(seeAll);
    await tester.pump();
    final travel = amountFor('Travel');
    final reserve = amountFor('Reserve');
    if (travel.evaluate().isEmpty) {
      await waitUntil(tester, () => travel.evaluate().isNotEmpty);
    }

    expect(tester.widget<CurrencyDisplayer>(travel).amountToConvert, 42);
    await waitUntil(tester, () => reserve.evaluate().isNotEmpty);
    expect(tester.widget<CurrencyDisplayer>(reserve).amountToConvert, 0);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('account list and group expansion respect reduced motion', (
    tester,
  ) async {
    await pumpAccountDashboard(tester);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final seeAll = find.text(t.ui_actions.see_all_count(n: 5));
    final showLess = find.text(t.ui_actions.show_less);
    final group = find.byType(ExpansionTile);
    final groupName = find.text('Group');
    final groupAccount = find.text('refresh-account').hitTestable();
    final extraAccount = find.text('Travel').hitTestable();

    await waitUntil(tester, () => seeAll.evaluate().isNotEmpty);
    await tester.tap(groupName);
    await tester.tap(seeAll);
    await tester.pump();
    expect(groupAccount, findsNothing);
    expect(extraAccount, findsNothing);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    expect(groupAccount, findsOneWidget);
    expect(extraAccount, findsOneWidget);
    expect(
      tester.widget<ExpansionTile>(group).expansionAnimationStyle,
      AnimationStyle.noAnimation,
    );
    expect(
      tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).duration,
      Duration.zero,
    );

    await tester.tap(showLess);
    await tester.pump();
    expect(find.text('Travel'), findsNothing);
    expect(groupAccount, findsOneWidget);
    await tester.tap(seeAll);
    await tester.pump();
    expect(extraAccount, findsOneWidget);

    await tester.tap(groupName);
    await tester.pump();
    expect(groupAccount, findsNothing);
    await tester.tap(groupName);
    await tester.pump();
    expect(groupAccount, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('manage a remembered vacation label from the hub', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final service = TagService.instance;
    final tag = Tag(id: 'test-trip', name: 'Beach trip', color: '#4385be');
    final replacementTag = Tag(
      id: 'test-trip-next',
      name: 'City trip',
      color: '#4385be',
    );
    await tester.runAsync(() => service.insertTag(tag));
    await tester.runAsync(() => service.insertTag(replacementTag));
    addTearDown(() => service.deleteTag(tag.id));
    addTearDown(() => service.deleteTag(replacementTag.id));

    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    Future<void> pumpDashboard() {
      return tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            theme: ThemeData(
              colorScheme: scheme,
              extensions: [AppColors.fromColorScheme(scheme)],
            ),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(child: Text('User')),
                    VacationModeButton(),
                    Icon(Icons.visibility_rounded),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    await pumpDashboard();
    Future<void> waitForRememberedTag(String name) => waitUntil(
      tester,
      () => find.descendant(
        of: find.byType(SwitchListTile),
        matching: find.text(name),
      ).evaluate().isNotEmpty,
    );

    await tester.tap(find.byTooltip(t.vacation.title));
    await waitUntil(
      tester,
      () => find.text(t.vacation.choose_tag).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.vacation.choose_tag));
    await waitUntil(tester, () => find.text(tag.name).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    await tester.tap(find.text(tag.name));
    await waitForRememberedTag(tag.name);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await waitUntil(tester, () => find.byType(InputChip).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text(tag.name), findsOneWidget);

    await tester.tap(find.byTooltip(t.vacation.stop));
    await waitUntil(tester, () => find.byType(InputChip).evaluate().isEmpty);
    expect(
      await tester.runAsync(() => service.watchVacationTag().first),
      isNull,
    );
    final remembered = await tester.runAsync(
      () => service.watchVacationMode().first,
    );
    expect(remembered?.tag?.id, tag.id);
    expect(remembered?.isEnabled, isFalse);

    final renamedTag = tag.copyWith(name: 'A new name for Beach trip');
    await tester.runAsync(() => service.updateTag(renamedTag));
    await tester.pumpWidget(const SizedBox());
    await pumpDashboard();

    await tester.tap(find.byTooltip(t.vacation.title));
    await waitForRememberedTag(renamedTag.name);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.vacation.change_tag));
    await waitUntil(
      tester,
      () => find.text(replacementTag.name).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(replacementTag.name));
    await waitForRememberedTag(replacementTag.name);
    await tester.pumpAndSettle();
    final changed = await tester.runAsync(
      () => service.watchVacationMode().first,
    );
    expect(changed?.tag?.id, replacementTag.id);
    expect(changed?.isEnabled, isFalse);

    await tester.tap(find.byType(SwitchListTile));
    await waitUntil(
      tester,
      () => tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
    );
    expect(find.text(t.vacation.description), findsNothing);
    expect(
      (await tester.runAsync(() => service.watchVacationTag().first))?.id,
      replacementTag.id,
    );
    await tester.pageBack();
    await waitUntil(tester, () => find.byType(InputChip).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.text(replacementTag.name),
      ),
      findsOneWidget,
    );

    final today = DateTime.now();
    final trip = (await tester.runAsync(
      () => VacationService.instance.createVacation(
        name: 'Scheduled trip',
        startDate: today,
        endDate: today,
      ),
    ))!;
    addTearDown(() => service.deleteTag(trip.id));

    await waitUntil(tester, () => find.text(trip.name).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(tester.widget<InputChip>(find.byType(InputChip)).onDeleted, isNull);
    expect(find.byTooltip(t.vacation.stop), findsNothing);
    await tester.tap(find.byTooltip(t.vacation.title));
    final paused = find.text(
      t.vacation.indefinite_paused(tag: replacementTag.name),
    );
    await waitUntil(tester, () => paused.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    final modeSwitch = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(modeSwitch).value, isTrue);

    await tester.tap(modeSwitch);
    await waitForRememberedTag(replacementTag.name);
    expect(tester.widget<SwitchListTile>(modeSwitch).value, isFalse);
    await tester.pageBack();
    await waitUntil(
      tester,
      () => find.descendant(
        of: find.byType(InputChip),
        matching: find.text(trip.name),
      ).evaluate().isNotEmpty,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test(
    'an imported purchase needs a category and respects the account currency',
    () async {
      final account = (await AccountService.instance
          .getAccountById('refresh-account')
          .first)!;
      for (final code in ['EUR', 'RUB']) {
        final form = TransactionFormController(
          mode: TransactionType.expense,
          expensePrefill: (
            account: account,
            amount: 163.42,
            currency: Currency(name: code, code: code, symbol: code),
            merchant: 'Example shop',
          ),
        )..initialize();
        addTearDown(form.dispose);
        await form.waitForFormDefaults();
        expect(form.fromAccount?.id, account.id);
        expect(form.titleController.text, 'Example shop');
        expect(form.selectedCategory, isNull);
        expect(form.transactionValue, code == 'EUR' ? 163.42 : 0);
        expect(form.purchaseAmount, code == 'RUB' ? 163.42 : null);
        expect(form.purchaseCurrency?.code, code == 'RUB' ? 'RUB' : null);
      }
    },
  );

  test(
    'an imported purchase keeps the edited amount through currency changes',
    () async {
      final euroAccount = (await AccountService.instance
          .getAccountById('refresh-account')
          .first)!;
      final euro = Currency.fromDB(currencyInDB: euroAccount.currency);
      final ruble = Currency(code: 'RUB', name: 'Ruble', symbol: '₽');
      final dollar = Currency(code: 'USD', name: 'Dollar', symbol: 'USD');
      final rubleAccount = Account.fromDB(
        euroAccount.copyWith(id: 'ruble'),
        ruble,
      );
      final otherRubleAccount = Account.fromDB(
        euroAccount.copyWith(id: 'other-ruble'),
        ruble,
      );
      final dollarAccount = Account.fromDB(
        euroAccount.copyWith(id: 'dollar'),
        dollar,
      );
      final form = TransactionFormController(
        mode: TransactionType.expense,
        expensePrefill: (
          account: euroAccount,
          amount: 20,
          currency: euro,
          merchant: null,
        ),
      )..initialize();
      addTearDown(form.dispose);
      await form.waitForFormDefaults();

      form.amountTextController.text = '21.50';
      form.setFromAccount(rubleAccount);
      expect(form.purchaseCurrency?.code, 'EUR');
      expect(form.purchaseAmount, 21.50);
      expect(form.transactionValue, 0);

      form.applyAmountFromSelector(2150);
      form.onTransactionTypeChanged(TransactionType.transfer);
      form.applyTransferSourceAmount(90);
      form.onTransactionTypeChanged(TransactionType.expense);
      expect(form.transactionValue, 2150);
      expect(form.purchaseAmount, 21.50);
      form.setFromAccount(otherRubleAccount);
      expect(form.transactionValue, 2150);
      expect(form.purchaseAmount, 21.50);

      form.setFromAccount(dollarAccount);
      expect(form.transactionValue, 0);
      expect(form.purchaseCurrency?.code, 'EUR');
      expect(form.purchaseAmount, 21.50);

      form.purchaseAmountController.text = '22,25';
      form.onPurchaseAmountChanged('22,25');
      form.setFromAccount(euroAccount);
      expect(form.showsPurchaseReceipt, isFalse);
      expect(form.transactionValue, 22.25);

      form.setFromAccount(rubleAccount);
      expect(form.purchaseCurrency?.code, 'EUR');
      expect(form.purchaseAmount, 22.25);
      expect(form.transactionValue, 0);

      form.applyAmountFromSelector(2225);
      form.setPurchaseCurrency(null);
      form.onTransactionTypeChanged(TransactionType.transfer);
      form.applyTransferSourceAmount(90);
      form.onTransactionTypeChanged(TransactionType.expense);
      form.setFromAccount(euroAccount);
      expect(form.showsPurchaseReceipt, isFalse);
      expect(form.transactionValue, 2225);
    },
  );

  testWidgets('a cross-currency import saves only after entering the charge', (
    tester,
  ) async {
    final priorTransaction =
        DefaultTransactionValuesService.lastCreatedTransaction.value;
    addTearDown(() {
      DefaultTransactionValuesService.lastCreatedTransaction.value =
          priorTransaction;
    });

    final form = (await tester.runAsync(() async {
      final euroAccount = (await AccountService.instance
          .getAccountById('refresh-account')
          .first)!;
      final euro = Currency.fromDB(currencyInDB: euroAccount.currency);
      final ruble = (await (db.select(
        db.currencies,
      )..where((c) => c.code.equals('RUB'))).getSingle());
      final rubleAccount = Account.fromDB(
        euroAccount.copyWith(id: 'import-ruble', name: 'Import ruble'),
        ruble,
      );
      await AccountService.instance.insertAccount(rubleAccount);
      addTearDown(() => AccountService.instance.deleteAccount(rubleAccount.id));

      final rate = ExchangeRateInDB(
        id: 'import-ruble-rate',
        date: DateTime.now().subtract(const Duration(minutes: 1)),
        currencyCode: 'RUB',
        exchangeRate: 0.01,
      );
      await db.into(db.exchangeRates).insert(rate);
      addTearDown(
        () => (db.delete(
          db.exchangeRates,
        )..where((r) => r.id.equals(rate.id))).go(),
      );

      final form = TransactionFormController(
        mode: TransactionType.expense,
        expensePrefill: (
          account: euroAccount,
          amount: 20,
          currency: euro,
          merchant: 'Import example',
        ),
      )..initialize();
      addTearDown(form.dispose);
      await form.waitForFormDefaults();
      form.selectedCategory =
          (await CategoryService.instance.getMainCategories().first).firstWhere(
            (category) => category.type.isExpense,
          );
      form.onTransactionTypeChanged(TransactionType.transfer);
      form.applyTransferSourceAmount(90);
      form.onTransactionTypeChanged(TransactionType.expense);
      expect(form.transactionValue, 20);
      form.setFromAccount(rubleAccount);
      return form;
    }))!;

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          scaffoldMessengerKey: snackbarKey,
          home: const Scaffold(),
        ),
      ),
    );
    const formKey = ValueKey('import-form');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(key: formKey)),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byKey(formKey));

    expect(form.purchaseCurrency?.code, 'EUR');
    expect(form.purchaseAmount, 20);
    expect(form.amountTextController.text, isEmpty);
    await tester.runAsync(() => form.submitForm(context));
    await tester.pumpAndSettle();
    expect(find.text(t.ferux_fx.enter_charge), findsOneWidget);

    Future<List<TransactionInDB>> savedRows() => (db.select(
      db.transactions,
    )..where((row) => row.accountID.equals('import-ruble'))).get();
    expect(await tester.runAsync(savedRows), isEmpty);

    await tester.runAsync(() async {
      final rubleAccount = form.fromAccount;
      final estimate = form.estimatePurchaseCharge(context);
      expect(form.isEstimatingPurchaseCharge, isTrue);
      form.setFromAccount(form.expensePrefill!.account);
      form.setFromAccount(rubleAccount);
      await estimate;
      expect(form.transactionValue, 0);

      await form.estimatePurchaseCharge(context);
      expect(form.transactionValue, 2000);
      expect(form.isPurchaseChargeEstimated, isTrue);
      form.onTransactionTypeChanged(TransactionType.transfer);
      expect(form.transactionValue, 0);
      form.onTransactionTypeChanged(TransactionType.expense);
      expect(form.isPurchaseChargeEstimated, isTrue);
      form.confirmEstimatedCharge();
      final lateEstimate = form.estimatePurchaseCharge(context);
      form.amountTextController.text = '2035';
      await lateEstimate;
      expect(form.transactionValue, 2035);
      await form.submitForm(context);
    });
    await tester.pumpAndSettle();
    expect(find.byKey(formKey), findsNothing);

    final row = (await tester.runAsync(savedRows))!.single;
    expect(row.value, -2035);
    final saved = await tester.runAsync(
      () => TransactionService.instance.getTransactionById(row.id).first,
    );
    expect(saved?.purchaseReceipt?.amount, 20);
    expect(saved?.purchaseReceipt?.currency.code, 'EUR');
    expect(saved?.purchaseReceipt?.estimatedCharge, isFalse);
    final reopened = TransactionFormController(transactionToEdit: saved)
      ..initialize();
    addTearDown(reopened.dispose);
    expect(reopened.purchaseCurrency?.code, 'EUR');
    expect(reopened.purchaseAmount, 20);
    expect(reopened.transactionValue, 2035);
  });

  test(
    'a vacation follows entry time and only tags new one-time expenses',
    () async {
      final service = TagService.instance;
      final tag = Tag(id: 'holiday', name: 'Holiday', color: '#4385be');
      await service.insertTag(tag);
      addTearDown(() => service.deleteTag(tag.id));
      await service.setVacationTag(tag);

      final form = TransactionFormController(mode: TransactionType.expense)
        ..initialize();
      addTearDown(form.dispose);
      await form.waitForFormDefaults();
      form.setDate(DateTime(2019));
      expect(form.tags.map((t) => t.id), [tag.id]);
      expect(form.reusableTagIds, isEmpty);

      form.onTransactionTypeChanged(TransactionType.transfer);
      expect(form.tags, isEmpty);
      form.onTransactionTypeChanged(TransactionType.expense);
      form.setRecurrency(
        const RecurrencyData.infinite(intervalPeriod: Periodicity.month),
      );
      expect(form.tags, isEmpty);
      form.setRecurrency(const RecurrencyData.noRepeat());
      expect(form.tags.single.id, tag.id);
      form.removeTag(tag);
      expect(form.tags, isEmpty);
      expect((await service.watchVacationTag().first)?.id, tag.id);

      await service.setVacationTag(null);
      final nextForm = TransactionFormController(mode: TransactionType.expense)
        ..initialize();
      addTearDown(nextForm.dispose);
      await nextForm.waitForFormDefaults();
      expect(nextForm.tags, isEmpty);
    },
  );

  testWidgets('a ticket booked before departure can be linked and unlinked', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final trip = await tester.runAsync(() async {
      final category = (await db.select(db.categories).get()).first;
      final now = DateTime.now();
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: 'early-flight',
              title: 'Flight to Lisbon',
              date: now.subtract(const Duration(days: 3)),
              accountID: 'refresh-account',
              value: -79,
              categoryID: category.id,
              isHidden: false,
              type: TransactionType.expense,
            ),
          );
      return VacationService.instance.createVacation(
        name: 'Lisbon',
        startDate: now,
        endDate: now,
      );
    });
    addTearDown(() => TagService.instance.deleteTag(trip!.id));
    addTearDown(
      () => db.customUpdate(
        "DELETE FROM transactions WHERE id = 'early-flight'",
        updates: {db.transactions},
      ),
    );

    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [AppColors.fromColorScheme(scheme)],
          ),
          home: const VacationsPage(),
        ),
      ),
    );

    Future<void> tapText(String text) async {
      final target = find.text(text);
      await waitUntil(tester, () => target.evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(target.first);
      await tester.tap(target.first);
    }

    await tapText('Lisbon');
    await tapText(t.vacation.add_expenses);
    await tapText('Flight to Lisbon');
    await tapText(t.vacation.add_selected(count: 1));
    bool showsTotal(double total) => tester
        .widgetList<CurrencyDisplayer>(find.byType(CurrencyDisplayer))
        .any(
          (amount) =>
              amount.currency == null && amount.amountToConvert == total,
        );

    await waitUntil(tester, () => showsTotal(79));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byTooltip(t.vacation.remove_expense));
    await waitUntil(tester, () => showsTotal(0));
    expect(find.text(t.vacation.no_expenses), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test(
    'the date of entry controls the trip, even with a backdated receipt',
    () async {
      final vacations = VacationService.instance;
      final now = DateTime.now();
      final lastWeek = DateTime(now.year, now.month, now.day - 7);
      final trip = await vacations.createVacation(
        name: 'Rome',
        startDate: now,
        endDate: now,
      );
      addTearDown(() => TagService.instance.deleteTag(trip.id));

      final current = TransactionFormController(mode: TransactionType.expense)
        ..initialize();
      addTearDown(current.dispose);
      await current.waitForFormDefaults();
      current.setDate(lastWeek);
      expect(current.tags.single.id, trip.id);
      expect(current.reusableTagIds, isEmpty);

      await vacations.updateVacation(
        trip.id,
        name: trip.name,
        startDate: lastWeek,
        endDate: lastWeek,
      );
      final later = TransactionFormController(mode: TransactionType.expense)
        ..initialize();
      addTearDown(later.dispose);
      await later.waitForFormDefaults();
      later.setDate(lastWeek);
      expect(later.tags, isEmpty);
    },
  );

  test(
    'excluded reserves reduce available balance while capital is preserved',
    () async {
      final accountService = AccountService.instance;
      final date = DateTime.now();
      const available = DashboardBalanceScope.available;
      const netWorth = DashboardBalanceScope.netWorth;
      final originalCapital = await netWorth.watchBalance().first;
      final originalAvailable = await available.watchBalance().first;

      for (final (id, openingBalance, included) in [
        ('working-account', 10000.0, true),
        ('excluded-reserve', 0.0, false),
      ]) {
        await accountService.insertAccount(
          Account(
            id: id,
            name: id,
            iniValue: openingBalance,
            date: date.subtract(const Duration(days: 1)),
            type: AccountType.money,
            iconId: 'wallet',
            displayOrder: 0,
            includeInAvailable: included,
            currency: const CurrencyInDB(
              code: 'EUR',
              symbol: '€',
              name: 'Euro',
              decimalPlaces: 2,
              isDefault: true,
              type: 0,
            ),
          ),
        );
      }

      expect(await available.watchBalance().first, originalAvailable + 10000);
      final afterTransfer = available.watchBalance().firstWhere(
        (value) => value == originalAvailable + 5000,
      );
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: 'transfer-to-reserve',
              accountID: 'working-account',
              receivingAccountID: 'excluded-reserve',
              date: date,
              value: 5000,
              type: TransactionType.transfer,
              isHidden: false,
            ),
          );
      expect(await afterTransfer, originalAvailable + 5000);
      expect(await netWorth.watchBalance().first, originalCapital + 10000);

      final noAvailableBalance = available.watchBalance().firstWhere(
        (value) => value == 0,
      );
      final accounts = await accountService.getAccounts().first;
      await db.transaction(() async {
        for (final account in accounts) {
          await accountService.updateAccount(
            Account.fromDB(
              account,
              account.currency,
              includeInAvailable: false,
            ),
          );
        }
      });
      expect(await noAvailableBalance, 0);
      expect(await netWorth.watchBalance().first, originalCapital + 10000);
    },
  );
}
