import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/details/utils/transaction_details.utils.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_security_trade_section.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:provider/provider.dart';

import '../../support/isolated_app_db.dart';
import '../../support/wait_for_change.dart';

void main() {
  useIsolatedAppDatabase();
  late final db = AppDB.instance;
  late final service = TransactionService.instance;
  late final rates = ExchangeRateService.instance;
  final due = DateTime(2026, 1, 15);
  final security = SecurityInDB(
    id: 'eur-stock',
    name: 'Stock',
    type: SecurityType.stock,
    currencyId: 'EUR',
    currentPrice: 10,
  );

  setUpAll(() async {
    await rates.changePreferredCurrency('EUR');
    await db.into(db.securities).insert(security);
  });

  setUp(() => rates.deleteExchangeRates());

  Future<Account> broker(String id) async {
    await db
        .into(db.accounts)
        .insert(
          AccountInDB(
            id: id,
            name: id,
            currencyId: 'RUB',
            iniValue: 5000,
            date: DateTime(2020),
            type: AccountType.investment,
            trackingMode: AccountTrackingMode.transactions,
            isSaving: false,
            displayOrder: 0,
            iconId: 'wallet',
          ),
        );
    return (await AccountService.instance.getAccountById(id).first)!;
  }

  Future<void> addRate([double rate = 0.01]) async {
    await rates.insertOrUpdateExchangeRate(
      ExchangeRateInDB(
        id: 'rate',
        currencyCode: 'RUB',
        date: due,
        exchangeRate: rate,
      ),
    );
  }

  Future<BuildContext> mount(
    WidgetTester tester, [
    TransactionFormController? form,
  ]) async {
    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          scaffoldMessengerKey: snackbarKey,
          theme: ThemeData(
            colorScheme: scheme,
            extensions: [AppColors.fromColorScheme(scheme)],
          ),
          home: const Scaffold(),
        ),
      ),
    );
    const key = ValueKey('trade');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            key: key,
            body: form == null
                ? null
                : ChangeNotifierProvider.value(
                    value: form,
                    child: const SingleChildScrollView(
                      child: TransactionFormSecurityTradeSection(),
                    ),
                  ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byKey(key));
  }

  for (final sell in [false, true]) {
    testWidgets('a foreign trade needs a real cash amount when sell=$sell', (
      tester,
    ) async {
      final id = sell ? 'sale' : 'purchase';
      final form = (await tester.runAsync(() async {
        final account = await broker(id);
        if (sell) {
          await service.insertTransaction(
            TransactionInDB(
              id: 'original',
              accountID: id,
              date: due,
              type: TransactionType.investment,
              securityID: security.id,
              quantity: 3,
              pricePerUnit: 10,
              value: -3000,
              isHidden: false,
            ),
          );
        }
        final form = TransactionFormController(
          mode: TransactionType.investment,
          fromAccount: account,
          security: security,
          isSell: sell,
        )..initialize();
        form.quantityController.text = '2';
        await waitForChange(form, () => form.securityCurrency != null);
        return form;
      }))!;
      addTearDown(form.dispose);
      final context = await mount(tester, form);
      expect(find.text(t.ferux_fx.enter_trade_total), findsOneWidget);
      expect(form.securityTradeConvertedValue, isNull);
      expect(form.tradeTotalController.text, isEmpty);
      await tester.runAsync(() => form.submitForm(context));
      await tester.pumpAndSettle();

      Future<List<TransactionInDB>> rows() async {
        final trades = await (db.select(
          db.transactions,
        )..where((row) => row.accountID.equals(id))).get();
        return trades.where((row) => row.id != 'original').toList();
      }

      expect(await tester.runAsync(rows), isEmpty);

      for (final invalid in ['0', 'NaN']) {
        form.tradeTotalController.text = invalid;
        await tester.runAsync(() => form.submitForm(context));
        expect(await tester.runAsync(rows), isEmpty);
      }

      final field = find.byWidgetPredicate(
        (w) => w is TextFormField && w.controller == form.tradeTotalController,
      );
      await tester.enterText(field, '2035');
      await tester.runAsync(() async {
        form.setDate(due);
        form.setDate(due.subtract(const Duration(days: 1)));
        form.setDate(due);
        await addRate();
        await waitForChange(form, () => form.securityToAccountRate == 100);
      });
      await tester.pumpAndSettle();
      expect(form.securityTradeConvertedValue, 2000);
      expect(form.securityTradeCashAmount, 2035);
      snackbarKey.currentState!.removeCurrentSnackBar();
      await tester.runAsync(() => form.submitForm(context));
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(rows))!.single;
      expect(
        (saved.quantity, saved.pricePerUnit, saved.value),
        (sell ? -2 : 2, 10, sell ? 2035 : -2035),
      );
    });
  }

  testWidgets(
    'a quote restores automatic conversion and a note keeps the original cash',
    (tester) async {
      final form = (await tester.runAsync(() async {
        final form = TransactionFormController(
          mode: TransactionType.investment,
          fromAccount: await broker('automatic'),
          security: security,
        )..initialize();
        form.quantityController.text = '2';
        await waitForChange(form, () => form.securityCurrency != null);
        await addRate();
        await waitForChange(form, () => form.securityToAccountRate == 100);
        return form;
      }))!;
      addTearDown(form.dispose);
      expect(form.isTradeTotalCustom, isFalse);
      expect(form.securityTradeCashAmount, 2000);
      final context = await mount(tester, form);
      await tester.runAsync(() => form.submitForm(context));
      await tester.pumpAndSettle();

      final edit = (await tester.runAsync(() async {
        await rates.deleteExchangeRates();
        final row = await (db.select(
          db.transactions,
        )..where((row) => row.accountID.equals('automatic'))).getSingle();
        final original = (await service.getTransactionById(row.id).first)!;
        final edit = TransactionFormController(transactionToEdit: original)
          ..initialize();
        await waitForChange(edit, () => edit.securityCurrency != null);
        edit.notesController.text = 'Edited';
        return edit;
      }))!;
      addTearDown(edit.dispose);
      final editContext = await mount(tester, edit);
      await tester.runAsync(() => edit.submitForm(editContext));
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () => service.getTransactionById(edit.transactionToEdit!.id).first,
      ))!;
      expect(
        (saved.notes, saved.quantity, saved.pricePerUnit, saved.value),
        ('Edited', 2, 10, -2000),
      );
    },
  );

  Future<TransactionFormController> editTrade(
    String id, {
    double cash = 2000,
    double? quantity = 2,
    double? price = 10,
  }) async {
    await broker(id);
    await addRate();
    await service.insertTransaction(
      TransactionInDB(
        id: id,
        accountID: id,
        date: due,
        type: TransactionType.investment,
        securityID: security.id,
        quantity: quantity,
        pricePerUnit: price,
        value: -cash,
        isHidden: false,
      ),
    );
    final row = (await service.getTransactionById(id).first)!;
    final edit = TransactionFormController(transactionToEdit: row)
      ..initialize();
    addTearDown(edit.dispose);
    await waitForChange(edit, () => edit.securityToAccountRate == 100);
    return edit;
  }

  testWidgets(
    'reopening an automatic purchase recalculates quantity and price',
    (tester) async {
      final edit = (await tester.runAsync(() => editTrade('auto-edit')))!;
      expect(edit.isTradeTotalCustom, isFalse);
      edit.quantityController.text = '3';
      expect(edit.securityTradeCashAmount, 3000);
      edit.priceController.text = '11';
      expect(edit.securityTradeCashAmount, 3300);
      final context = await mount(tester, edit);
      await tester.runAsync(() => edit.submitForm(context));
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () => service.getTransactionById('auto-edit').first,
      ))!;
      expect((saved.quantity, saved.pricePerUnit, saved.value), (3, 11, -3300));
    },
  );

  testWidgets('a quote update during a note edit preserves the saved cash', (
    tester,
  ) async {
    final edit = (await tester.runAsync(() => editTrade('note-edit')))!;
    final context = await mount(tester, edit);
    edit.notesController.text = 'Paid';
    await tester.runAsync(() async {
      await addRate(0.005);
      await waitForChange(edit, () => edit.securityToAccountRate == 200);
    });
    await tester.pumpAndSettle();
    expect(edit.securityTradeConvertedValue, 4000);
    expect(edit.securityTradeCashAmount, 2000);
    await tester.runAsync(() => edit.submitForm(context));
    await tester.pumpAndSettle();
    final saved = (await tester.runAsync(
      () => service.getTransactionById('note-edit').first,
    ))!;
    expect((saved.notes, saved.value), ('Paid', -2000));
  });

  testWidgets('manual amounts stay fixed when the quantity changes', (
    tester,
  ) async {
    final edit = (await tester.runAsync(
      () => editTrade('manual-edit', cash: 2035),
    ))!;
    expect(edit.isTradeTotalCustom, isTrue);
    edit.quantityController.text = '3';
    expect(edit.securityTradeCashAmount, 2035);

    edit.setTradeTotalCustom(false);
    expect(edit.securityTradeCashAmount, 3000);
    edit.setTradeTotalCustom(true);
    edit.tradeTotalController.text = '3040';
    edit.quantityController.text = '4';
    expect(edit.securityTradeCashAmount, 3040);
  });

  test('an incomplete restored trade retains its saved amount', () async {
    final missingPrice = await editTrade('missing-price', price: null);
    final missingQuantity = await editTrade('missing-quantity', quantity: null);
    for (final edit in [missingPrice, missingQuantity]) {
      expect(edit.isTradeTotalCustom, isTrue);
      expect(edit.securityTradeCashAmount, 2000);
    }
  });

  testWidgets('a recurring trade waits for its payment date quote', (
    tester,
  ) async {
    final rule = (await tester.runAsync(() async {
      final account = await broker('recurring');
      await service.insertTransaction(
        TransactionInDB(
          id: 'rule',
          accountID: account.id,
          date: due,
          type: TransactionType.investment,
          securityID: security.id,
          quantity: 1,
          pricePerUnit: 20,
          value: -2000,
          intervalEach: 1,
          intervalPeriod: Periodicity.month,
          remainingTransactions: 4,
          isHidden: false,
        ),
      );
      return service.getTransactionById('rule').first;
    }))!;
    final context = await mount(tester);

    Future<void> waitForFeedback(String text) async {
      final message = find.text(text);
      for (var i = 0; i < 50 && message.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(message, findsOneWidget);
    }

    Future<List<TransactionInDB>> rows() => (db.select(
      db.transactions,
    )..where((row) => row.accountID.equals('recurring'))).get();
    final accept = getPayActions(context, rule).first.onClick!;
    accept();
    await waitForFeedback(t.ferux_fx.recurring_trade_rate_missing);
    final unchanged = (await tester.runAsync(rows))!.single;
    expect((unchanged.date, unchanged.remainingTransactions), (due, 4));

    snackbarKey.currentState!.removeCurrentSnackBar();
    await tester.runAsync(addRate);
    accept();
    await waitForFeedback(t.general.understood);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.general.understood));
    await waitForFeedback(t.transaction.new_success);
    final saved = (await tester.runAsync(rows))!;
    final payment = saved.singleWhere((row) => row.id != rule.id);
    final next = saved.singleWhere((row) => row.id == rule.id);
    expect(
      (payment.value, payment.quantity, payment.pricePerUnit),
      (-2000, 2, 10),
    );
    expect((next.date, next.remainingTransactions), (DateTime(2026, 2, 15), 3));
  });
}
