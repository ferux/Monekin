import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_date_separator.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_tile.dart';
import 'package:monekin/app/transactions/widgets/transaction_group.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  late final db = AppDB.instance;
  late final service = TransactionService.instance;
  late String categoryId;
  final today = DateTime.now();
  final yesterday = DateTime(today.year, today.month, today.day - 1);
  final tomorrow = DateTime(today.year, today.month, today.day + 1);

  setUpAll(() async {
    final categories = await CategoryService.instance.getMainCategories().first;
    categoryId = categories
        .firstWhere((category) => category.type.isExpense)
        .id;
    await db
        .into(db.accounts)
        .insert(
          AccountInDB(
            id: 'card',
            name: 'Card',
            currencyId: 'USD',
            date: DateTime(2020),
            iniValue: 1000,
            isSaving: false,
            type: AccountType.money,
            trackingMode: AccountTrackingMode.transactions,
            displayOrder: 0,
            iconId: 'wallet',
          ),
        );
  });

  TransactionInDB expense(String title, double value, DateTime date) =>
      TransactionInDB(
        id: title,
        title: title,
        categoryID: categoryId,
        accountID: 'card',
        date: date,
        type: TransactionType.expense,
        isHidden: false,
        value: -value,
      );

  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 300 && !condition(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(
      condition(),
      isTrue,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data)
          .join(', '),
    );
  }

  Future<void> showLedger(
    WidgetTester tester, {
    required bool separateUpcoming,
    TransactionFilterSet filters = const TransactionFilterSet(),
    bool showGroupDivider = true,
  }) async {
    final colors = ColorScheme.fromSeed(seedColor: brandBlue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(
            colorScheme: colors,
            extensions: [AppColors.fromColorScheme(colors)],
          ),
          home: Scaffold(
            body: TransactionListComponent(
              filters: filters,
              isScrollable: true,
              separateUpcoming: separateUpcoming,
              showGroupDivider: showGroupDivider,
              onEmptyList: const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await pumpUntil(
      tester,
      () => find.byType(GroupTotal).evaluate().isNotEmpty,
    );
  }

  Future<void> closeLedger(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  setUp(() async {
    final rows = await db.select(db.transactions).get();
    await service.deleteTransactions(rows.map((row) => row.id));
  });

  for (final separateUpcoming in [false, true]) {
    testWidgets(
      'collapsed history loads 80 linked payments and one earlier payment, upcoming $separateUpcoming',
      (tester) async {
        await tester.runAsync(() async {
          final noon = yesterday.add(const Duration(hours: 12));
          final children = [
            for (var i = 1; i < 80; i++)
              expense('Child $i', 1, noon.subtract(Duration(seconds: i))),
          ];
          await db.batch((batch) {
            batch.insertAll(db.transactions, [
              expense('Parent', 1, noon),
              ...children,
              expense(
                'Earlier',
                50,
                yesterday.subtract(const Duration(days: 1)),
              ),
              if (separateUpcoming) ...[
                expense('Future A', 2, tomorrow),
                expense('Future B', 3, tomorrow.add(const Duration(hours: 1))),
              ],
            ]);
          });
          await service.linkTransactions(
            'Parent',
            children.map((child) => child.id),
          );
          if (separateUpcoming) {
            await service.linkTransactions('Future A', ['Future B']);
          }
          final payments = await service
              .getTransactionsBySettlement(settled: true, limit: 40)
              .first;
          final page = await service.readLedgerPage(payments);
          expect(page.paymentCount, 40);
          expect(page.rows.single.group!.children, hasLength(79));
        });

        await showLedger(
          tester,
          separateUpcoming: separateUpcoming,
          showGroupDivider: false,
        );
        final state = tester.state<TransactionListComponentState>(
          find.byType(TransactionListComponent),
        );
        expect(state.currentPage, 1);
        final total = find.text(t.ferux_links.group_total).hitTestable();
        await tester.tap(total);
        await pumpUntil(
          tester,
          () => find.text('Earlier').hitTestable().evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(state.currentPage, 3);
        expect(find.text('Parent'), findsOneWidget);
        expect(find.text('Earlier'), findsOneWidget);
        expect(find.text('Child 1'), findsNothing);

        if (separateUpcoming) {
          final header = find.text(t.transaction.list.upcoming(n: 2));
          expect(header, findsOneWidget);
          await tester.tap(header);
          await tester.pumpAndSettle();
          expect(find.text('Future A').hitTestable(), findsOneWidget);
          expect(find.text('Future B').hitTestable(), findsOneWidget);
          expect(state.currentPage, 3);
        }
        await closeLedger(tester);
      },
    );

    testWidgets(
      'daily balances follow filters and group total covers both days, upcoming $separateUpcoming',
      (tester) async {
        await tester.runAsync(() async {
          await db.batch((batch) {
            batch.insertAll(db.transactions, [
              expense(
                'Dinner',
                50,
                yesterday.subtract(const Duration(minutes: 10)),
              ),
              expense(
                'Tips',
                5,
                yesterday.subtract(const Duration(minutes: 1)),
              ),
              expense('Taxi', 3, yesterday.add(const Duration(minutes: 8))),
            ]);
          });
          await service.linkTransactions('Dinner', ['Tips', 'Taxi']);
        });

        Iterable<double> amountsIn(Type type) => tester
            .widgetList<CurrencyDisplayer>(
              find.descendant(
                of: find.byType(type),
                matching: find.byType(CurrencyDisplayer),
              ),
            )
            .map((amount) => amount.amountToConvert);

        await showLedger(tester, separateUpcoming: separateUpcoming);
        await pumpUntil(
          tester,
          () =>
              amountsIn(TransactionListDateSeparator).contains(-55) &&
              amountsIn(TransactionListDateSeparator).contains(-3),
        );
        expect(amountsIn(TransactionListDateSeparator), [-3, -55]);
        expect(amountsIn(GroupTotal), [-58]);
        expect(find.byType(TransactionListTile), findsNWidgets(3));

        await showLedger(
          tester,
          separateUpcoming: separateUpcoming,
          filters: const TransactionFilterSet(minValue: 10),
        );
        await pumpUntil(
          tester,
          () =>
              amountsIn(TransactionListDateSeparator).length == 1 &&
              amountsIn(TransactionListDateSeparator).single == -50,
        );
        expect(amountsIn(TransactionListDateSeparator), [-50]);
        expect(amountsIn(GroupTotal), [-58]);
        expect(find.byType(TransactionListTile), findsOneWidget);
        expect(find.textContaining(t.ferux_links.all_linked), findsOneWidget);
        await closeLedger(tester);
      },
    );
  }
}
