import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  late final db = AppDB.instance;
  late final service = TransactionService.instance;
  final today = DateTime.now().subtract(const Duration(minutes: 1));

  Future<TransactionFormController> editSale(
    String id,
    DateTime saleDate, {
    double bought = 2,
    double sold = 2,
    double? previousSale,
  }) async {
    await db
        .into(db.accounts)
        .insert(
          AccountInDB(
            id: id,
            name: id,
            currencyId: 'USD',
            iniValue: 100,
            date: today.subtract(const Duration(days: 7)),
            type: AccountType.investment,
            trackingMode: AccountTrackingMode.transactions,
            isSaving: false,
            displayOrder: 0,
            iconId: 'wallet',
          ),
        );
    await db
        .into(db.securities)
        .insert(
          SecurityInDB(
            id: id,
            name: id,
            type: SecurityType.stock,
            currencyId: 'USD',
            currentPrice: 10,
          ),
        );

    // Restored files can contain a future sale already marked as reconciled.
    for (final (tradeId, date, qty) in [
      ('buy-$id', today.subtract(const Duration(days: 2)), bought),
      if (previousSale != null)
        ('partial-$id', today.subtract(const Duration(days: 1)), -previousSale),
      (id, saleDate, -sold),
    ]) {
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: tradeId,
              date: date,
              accountID: id,
              securityID: id,
              quantity: qty,
              pricePerUnit: 10,
              value: -qty * 10,
              type: TransactionType.investment,
              status: TransactionStatus.reconciled,
              isHidden: false,
            ),
          );
    }

    final sale = (await service.getTransactionById(id).first)!;
    final editor = TransactionFormController(transactionToEdit: sale);
    final loaded = Completer<void>();
    editor.addListener(() {
      if (!loaded.isCompleted && editor.securityTradeAvailableUnits != null) {
        loaded.complete();
      }
    });
    editor.initialize();
    await loaded.future.timeout(const Duration(seconds: 5));
    return editor;
  }

  Future<BuildContext> mountEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          scaffoldMessengerKey: snackbarKey,
          home: const Scaffold(),
        ),
      ),
    );
    const key = ValueKey('edit-sale');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(key: key)),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byKey(key));
  }

  testWidgets('a restored sale can reduce its deficit in stages', (
    tester,
  ) async {
    const id = 'repair';
    final editor = (await tester.runAsync(
      () => editSale(id, today, bought: 1, sold: 3),
    ))!;
    addTearDown(editor.dispose);
    final context = await mountEditor(tester);
    expect(editor.securityTradeAvailableUnits, 1);
    expect(editor.canSell(4), isFalse);
    expect(editor.canSell(2), isTrue);
    editor.quantityController.text = '2';
    await tester.runAsync(() => editor.submitForm(context));
    await tester.pumpAndSettle();
    final saved = (await tester.runAsync(
      () => service.getTransactionById(id).first,
    ))!;
    expect((saved.quantity, saved.value), (-2, 20));
  });

  for (final (initial, sold, rest) in [
    (1.0, 0.99999, 0.00001),
    (1000.0, 999.999, 0.001),
  ]) {
    testWidgets('the editor can sell the full $rest remaining units', (
      tester,
    ) async {
      final id = 'fraction-$initial';
      final editor = (await tester.runAsync(
        () => editSale(
          id,
          today,
          bought: initial,
          previousSale: sold,
          sold: rest / 2,
        ),
      ))!;
      addTearDown(editor.dispose);
      final context = await mountEditor(tester);
      expect(editor.canSell(rest), isTrue);
      expect(editor.canSell(rest + 1e-8), isFalse);
      editor.quantityController.text = rest.toString();
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () => service.getTransactionById(id).first,
      ))!;
      expect(saved.quantity, -rest);
    });
  }

  for (final future in [true, false]) {
    testWidgets('sale edit counts only effective units (future=$future)', (
      tester,
    ) async {
      final id = future ? 'future' : 'posted';
      final saleDate = today.add(Duration(days: future ? 2 : -1));
      final editor = (await tester.runAsync(() => editSale(id, saleDate)))!;
      addTearDown(editor.dispose);
      expect(editor.securityTradeAvailableUnits, 2);

      final context = await mountEditor(tester);

      editor.setDate(today);
      editor.quantityController.text = future ? '4' : '1';
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () => service.getTransactionById(id).first,
      ))!;
      if (future) {
        expect(find.text(t.assets.holdings.not_enough_units), findsOneWidget);
        expect((saved.quantity, saved.value, saved.date), (-2, 20, saleDate));
      } else {
        expect((saved.quantity, saved.value, saved.date), (-1, 10, today));
      }
    });
  }
}
