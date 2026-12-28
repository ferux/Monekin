import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import 'transaction_groups_test.dart' show expense, usd;

// Supply the two query results directly so the test drives the real slivers
// and gestures without waiting for SQLite or the device clock.
class _Ledger extends TransactionListComponent {
  const _Ledger({
    required super.scrollController,
    required this.upcomingCount,
    this.groupSize = 0,
  }) : super(
         filters: const TransactionFilterSet(),
         isScrollable: true,
         showGroupDivider: false,
         listPadding: const EdgeInsets.only(bottom: 64),
         onEmptyList: const SizedBox.shrink(),
       );

  final int upcomingCount;
  final int groupSize;

  @override
  TransactionListComponentState createState() => _LedgerState();
}

class _LedgerState extends TransactionListComponentState {
  @override
  Widget build(BuildContext context) {
    final count = (widget as _Ledger).upcomingCount;
    final size = (widget as _Ledger).groupSize;
    if (size > 0) {
      final children = List.generate(size - 1, (i) => expense('Tips $i', 1));
      final limit = currentPage * widget.limit;
      final group = TransactionGroup(
        children: children,
        nestedIds: children.take(limit - 1).map((child) => child.id).toSet(),
        totals: {usd: -size.toDouble()},
        estimated: false,
        days: 1,
      );
      return buildSplittedList(
        upcomingPage: const (rows: [], paymentCount: 0),
        settledPage: (
          paymentCount: limit > size ? size + 1 : limit,
          rows: [
            TransactionRow(expense('Parent', 1), group: group),
            if (limit > size) TransactionRow(expense('Earlier', 50)),
          ],
        ),
      );
    }

    return buildSplittedList(
      upcomingPage: (
        paymentCount: count,
        rows: List.generate(
          count,
          (i) => TransactionRow(expense('Future $i', 5)),
        ),
      ),
      settledPage: (
        paymentCount: 24,
        rows: List.generate(
          24,
          (i) => TransactionRow(expense('Posted $i', 10)),
        ),
      ),
    );
  }
}

void main() {
  late ScrollController controller;
  final header = find.text('3 upcoming transactions');
  final ledger = find.byType(CustomScrollView);

  Future<void> openLedger(
    WidgetTester tester, {
    int count = 3,
    int groupSize = 0,
    bool reduceMotion = false,
  }) async {
    controller = ScrollController();
    addTearDown(controller.dispose);
    final colors = ColorScheme.fromSeed(seedColor: brandBlue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(
            colorScheme: colors,
            extensions: [AppColors.fromColorScheme(colors)],
          ),
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(disableAnimations: reduceMotion),
              child: SizedBox(
                width: 360,
                height: 480,
                child: _Ledger(
                  scrollController: controller,
                  upcomingCount: count,
                  groupSize: groupSize,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('collapsing two full pages reveals the next payment', (
    tester,
  ) async {
    await openLedger(tester, count: 0, groupSize: 80);
    await tester.tap(find.text('Group total'));
    await tester.pumpAndSettle();
    expect(find.text('Earlier').hitTestable(), findsOneWidget);
    expect(tester.state<_LedgerState>(find.byType(_Ledger)).currentPage, 3);
  });

  testWidgets('a drag from history stops at the header until a new gesture', (
    tester,
  ) async {
    await openLedger(tester);
    final initialHeader = tester.getTopLeft(header);
    await tester.drag(ledger, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));

    final drag = await tester.startGesture(const Offset(140, 50));
    await drag.moveBy(const Offset(0, 30));
    await drag.moveBy(const Offset(0, 235));
    await tester.pump();
    expect(controller.offset, 0);
    await drag.moveBy(const Offset(0, 95));
    await tester.pump();
    expect(controller.offset, 0);
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header), initialHeader);

    await tester.drag(ledger, const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(controller.offset, lessThan(0));
    expect(find.text('Future 0').hitTestable(), findsOneWidget);
  });

  testWidgets('reversing a single drag still stops at the header', (
    tester,
  ) async {
    await openLedger(tester);
    final drag = await tester.startGesture(const Offset(160, 240));
    await drag.moveBy(const Offset(0, -30));
    await drag.moveBy(const Offset(0, -90));
    await tester.pump();
    expect(controller.offset, greaterThan(0));
    await drag.moveBy(const Offset(0, 200));
    await tester.pump();
    expect(controller.offset, 0);
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });

  testWidgets(
    'a fling from history stops before showing upcoming transactions',
    (tester) async {
      await openLedger(tester);
      controller.jumpTo(320);
      await tester.pump();
      final offsets = <double>[];
      controller.addListener(() => offsets.add(controller.offset));
      await tester.fling(ledger, const Offset(0, 105), 3200);
      await tester.pumpAndSettle();
      expect(offsets, everyElement(greaterThanOrEqualTo(0)));
      expect(controller.offset, 0);
      expect(header.hitTestable(), findsOneWidget);

      await tester.fling(ledger, const Offset(0, 75), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, lessThan(0));
    },
  );

  for (final reduceMotion in [false, true]) {
    testWidgets(
      'two taps show and hide upcoming rows with reduced motion $reduceMotion',
      (tester) async {
        await openLedger(tester, reduceMotion: reduceMotion);
        final anchor = tester.getTopLeft(header);

        await tester.tap(header);
        await tester.pump();
        if (reduceMotion) {
          expect(controller.offset, controller.position.minScrollExtent);
        }
        await tester.pumpAndSettle();
        expect(controller.offset, controller.position.minScrollExtent);
        expect(find.text('Future 2').hitTestable(), findsOneWidget);
        expect(header.hitTestable(), findsOneWidget);

        await tester.tap(header);
        await tester.pumpAndSettle();
        expect(controller.offset, 0);
        expect(tester.getTopLeft(header), anchor);
      },
    );

    testWidgets('tap returns to the anchor with reduced motion $reduceMotion', (
      tester,
    ) async {
      await openLedger(tester, reduceMotion: reduceMotion);
      final initialHeader = tester.getTopLeft(header);
      await tester.drag(ledger, const Offset(0, 130));
      await tester.pumpAndSettle();
      expect(controller.offset, lessThan(0));

      await tester.tap(header);
      await tester.pump();
      if (reduceMotion) expect(controller.offset, 0);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(tester.getTopLeft(header), initialHeader);

      await tester.drag(ledger, const Offset(0, 90));
      await tester.pumpAndSettle();
      expect(controller.offset, lessThan(0));
    });
  }

  testWidgets(
    'a long upcoming section keeps the header in reach for the second tap',
    (tester) async {
      await openLedger(tester, count: 40);
      final longHeader = find.text('40 upcoming transactions');
      await tester.tap(longHeader);
      await tester.pumpAndSettle();

      expect(controller.offset, lessThan(0));
      expect(
        controller.offset,
        greaterThan(controller.position.minScrollExtent),
      );
      expect(find.text('Future 0').hitTestable(), findsOneWidget);
      expect(longHeader.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(longHeader).dy,
        lessThanOrEqualTo(tester.getBottomLeft(ledger).dy - 64),
      );

      await tester.tap(longHeader);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
    },
  );

  testWidgets('without upcoming rows the ordinary list still bounces', (
    tester,
  ) async {
    await openLedger(tester, count: 0);
    controller.jumpTo(80);
    await tester.pump();
    final drag = await tester.startGesture(const Offset(100, 100));
    await drag.moveBy(const Offset(0, 30));
    await drag.moveBy(const Offset(0, 150));
    await tester.pump();
    expect(controller.offset, lessThan(0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(0, 1));
  });
}
