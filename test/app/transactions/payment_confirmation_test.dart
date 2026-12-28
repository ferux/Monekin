import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/details/utils/transaction_details.utils.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();

  testWidgets('a stale confirmation cannot pay the same month twice', (
    tester,
  ) async {
    final service = TransactionService.instance;
    final db = AppDB.instance;
    final today = DateTime.now();
    final due = DateTime(today.year, today.month - 2, 15);
    final rule = (await tester.runAsync(() async {
      await db
          .into(db.accounts)
          .insert(
            AccountInDB(
              id: 'wallet',
              name: 'Wallet',
              currencyId: 'EUR',
              date: DateTime(2020),
              iniValue: 100,
              isSaving: false,
              type: AccountType.money,
              trackingMode: AccountTrackingMode.transactions,
              displayOrder: 0,
              iconId: 'wallet',
            ),
          );
      final categories = await CategoryService.instance
          .getMainCategories()
          .first;
      await service.insertTransaction(
        TransactionInDB(
          id: 'rule',
          accountID: 'wallet',
          categoryID: categories.firstWhere((c) => c.type.isExpense).id,
          type: TransactionType.expense,
          value: -10,
          date: due,
          intervalEach: 1,
          intervalPeriod: Periodicity.month,
          remainingTransactions: 4,
          isHidden: false,
        ),
      );
      return service.getTransactionById('rule').first;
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
    final context = tester.element(find.byType(Scaffold));

    Future<void> confirm(MoneyTransaction source, String feedback) async {
      snackbarKey.currentState!.removeCurrentSnackBar();
      getPayActions(context, source).first.onClick!();
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.general.understood));
      await tester.pumpAndSettle();
      final message = find.text(feedback);
      for (var i = 0; i < 50 && message.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(
        message,
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(', '),
      );
    }

    await confirm(rule, t.transaction.new_success);
    await confirm(rule, t.transaction.list.stale_payment);
    final next = (await tester.runAsync(() async {
      expect(await service.getTransactionsValueBalance().first, -10);
      expect(await db.select(db.transactions).get(), hasLength(2));
      return service.getTransactionById('rule').first;
    }))!;
    expect(next.date, DateTime(due.year, due.month + 1, 15));
    expect(next.remainingTransactions, 3);

    await confirm(next, t.transaction.new_success);
    await tester.runAsync(() async {
      expect(await service.getTransactionsValueBalance().first, -20);
      expect(
        (await service.getTransactionById('rule').first)!.remainingTransactions,
        2,
      );
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
