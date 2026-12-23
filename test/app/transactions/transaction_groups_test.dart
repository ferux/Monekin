import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/details/widgets/linked_transactions.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_tile.dart';
import 'package:monekin/app/transactions/widgets/transaction_group.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

final usd = Currency(code: 'USD', name: 'Dollar', symbol: r'$');

MoneyTransaction expense(String name, double value) {
  return MoneyTransaction(
    id: name,
    title: name,
    date: DateTime(2026, 12, 21, 20, 12),
    value: -value,
    currentValueInPreferredCurrency: -value,
    type: TransactionType.expense,
    isHidden: false,
    tags: const [],
    accountCurrency: usd,
    account: AccountInDB(
      id: 'card',
      name: 'Visa · 0042',
      iniValue: 0,
      date: DateTime(2020),
      type: AccountType.money,
      isSaving: false,
      trackingMode: AccountTrackingMode.transactions,
      iconId: 'wallet',
      displayOrder: 0,
      currencyId: 'USD',
    ),
    category: CategoryInDB(
      id: name,
      name: name,
      iconId: 'restaurant',
      color: '#237856',
      type: CategoryType.E,
      displayOrder: 0,
    ),
  );
}

Widget tile(MoneyTransaction tx) =>
    TransactionListTile(transaction: tx, heroTag: null, showDateTime: false);

Future<void> showBody(
  WidgetTester tester,
  Widget body, {
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final colors = ColorScheme.fromSeed(seedColor: brandBlue);
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: colors,
          extensions: [AppColors.fromColorScheme(colors)],
        ),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Scaffold(body: ListView(children: [body])),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final dinner = expense('Trattoria Luna', 50);
  final tips = expense('Tips', 5);
  final row = TransactionRow(
    dinner,
    group: TransactionGroup(
      children: [tips],
      nestedIds: {tips.id},
      totals: {usd: -55},
      estimated: false,
      days: 1,
    ),
  );

  testWidgets('a confirmed receipt shows the charge per EUR', (tester) async {
    final coffee = expense('Caffè Roma', 11)
      ..purchaseReceipt = PurchaseReceipt(
        amount: 10,
        currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
        estimatedCharge: false,
      );
    await showBody(tester, tile(coffee), scale: 1.3);
    expect(find.text('1 EUR = 1.10 USD'), findsOneWidget);
    expect(find.text('10.00\u00a0EUR'), findsOneWidget);
  });

  testWidgets('a first link offers both ways to add a payment', (tester) async {
    await showBody(tester, LinkAction(dinner));
    await tester.tap(find.text('Link'));
    await tester.pumpAndSettle();
    expect(find.text('Link to Trattoria Luna'), findsOneWidget);
    expect(find.text('Create new'), findsOneWidget);
    expect(find.text('Link existing'), findsOneWidget);
  });

  testWidgets('ledger collapse keeps the group total and parent amount', (
    tester,
  ) async {
    var collapsed = false;
    await showBody(
      tester,
      StatefulBuilder(
        builder: (context, update) => LinkedLedgerRow(
          row: row,
          tile: tile,
          collapsed: collapsed,
          toggle: () => update(() => collapsed = !collapsed),
        ),
      ),
      scale: 1.3,
    );
    expect(find.text('Tips'), findsOneWidget);

    await tester.tap(find.text('1 linked'));
    await tester.pumpAndSettle();
    expect(find.text('Tips'), findsNothing);
    expect(
      tester
          .widgetList<CurrencyDisplayer>(find.byType(CurrencyDisplayer))
          .map((w) => w.amountToConvert),
      [-50, -55],
    );
    await tester.tap(find.text('Group total'));
    await tester.pumpAndSettle();
    expect(find.text('Tips'), findsOneWidget);
  });

  testWidgets('details retain both link actions while collapsed', (
    tester,
  ) async {
    await showBody(tester, LinkedTransactions(row), scale: 1.3);
    expect(find.text('Tips'), findsOneWidget);
    await tester.tap(find.text('Linked transactions (1)'));
    await tester.pumpAndSettle();

    expect(find.text('Tips'), findsNothing);
    expect(find.text('Create new'), findsOneWidget);
    expect(find.text('Link existing'), findsOneWidget);
    expect(find.text('Group total'), findsOneWidget);
  });
}
