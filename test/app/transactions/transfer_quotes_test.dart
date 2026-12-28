import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/form/dialogs/amount_selector.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_dual_leg_amount_section.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:provider/provider.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  late final db = AppDB.instance;
  late final rates = ExchangeRateService.instance;
  final date = DateTime(2026, 1, 15);
  final accounts = <String, Account>{};

  setUpAll(() async {
    await rates.changePreferredCurrency('EUR');
    for (final (id, currency, places) in [
      ('euro', 'EUR', 2),
      ('spare', 'EUR', 2),
      ('ruble', 'RUB', 2),
      ('yen', 'JPY', 0),
      ('three', 'KWD', 3),
    ]) {
      await db
          .into(db.currencies)
          .insertOnConflictUpdate(
            CurrencyInDB(
              name: currency,
              code: currency,
              symbol: currency,
              decimalPlaces: places,
              isDefault: true,
              type: 0,
            ),
          );
      await db
          .into(db.accounts)
          .insert(
            AccountInDB(
              id: id,
              name: id,
              currencyId: currency,
              iniValue: 500,
              isSaving: false,
              displayOrder: 0,
              date: DateTime(2020),
              type: AccountType.money,
              trackingMode: AccountTrackingMode.transactions,
              iconId: 'wallet',
            ),
          );
      accounts[id] = (await AccountService.instance.getAccountById(id).first)!;
    }
  });

  setUp(() async {
    await rates.deleteExchangeRates();
    await db.delete(db.transactions).go();
  });

  Future<void> quote(String code, double value) async {
    await rates.insertOrUpdateExchangeRate(
      ExchangeRateInDB(
        id: code,
        currencyCode: code,
        date: date,
        exchangeRate: value,
      ),
    );
  }

  Future<TransactionFormController> transfer(
    String source,
    String destination,
  ) async {
    final form = TransactionFormController(
      mode: TransactionType.transfer,
      fromAccount: accounts[source],
      toAccount: accounts[destination],
    )..initialize();
    addTearDown(form.dispose);
    await form.waitForFormDefaults();
    form.setDate(date);
    form.applyTransferSourceAmount(20);
    return form;
  }

  Future<void> waitForCredit(
    TransactionFormController form,
    double expected,
  ) async {
    if (form.defaultTransferCredit == expected) return;
    final loaded = Completer<void>();
    void listener() {
      if (form.defaultTransferCredit == expected && !loaded.isCompleted) {
        loaded.complete();
      }
    }

    form.addListener(listener);
    try {
      await loaded.future.timeout(const Duration(seconds: 5));
    } finally {
      form.removeListener(listener);
    }
  }

  Future<BuildContext> mount(
    WidgetTester tester,
    TransactionFormController form,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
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
    const key = ValueKey('transfer');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            key: key,
            body: ChangeNotifierProvider.value(
              value: form,
              child: const Align(
                alignment: Alignment.centerRight,
                child: SizedBox(
                  width: 450,
                  child: TransactionFormDualLegAmountSection(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byKey(key));
  }

  Future<void> save(
    WidgetTester tester,
    TransactionFormController form,
    BuildContext context,
  ) async {
    snackbarKey.currentState!.removeCurrentSnackBar();
    await tester.runAsync(() => form.submitForm(context));
    await tester.pumpAndSettle();
    snackbarKey.currentState!.removeCurrentSnackBar();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('a transfer without rates needs a confirmed credit', (
    tester,
  ) async {
    final form = (await tester.runAsync(() => transfer('euro', 'ruble')))!;
    final context = await mount(tester, form);
    expect(find.text(t.ferux_fx.enter_transfer_credit), findsOneWidget);
    expect(form.transferCredit, isNull);
    await tester.runAsync(() => form.submitForm(context));
    await tester.pumpAndSettle();
    expect(
      await tester.runAsync(() => db.select(db.transactions).get()),
      isEmpty,
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(form.dualLegBottomCardKey),
        matching: find.byIcon(Icons.calculate_outlined),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<AmountSelector>(find.byType(AmountSelector)).initialAmount,
      0,
    );
    for (final digit in '2035'.split('')) {
      await tester.tap(find.text(digit));
      await tester.pump();
    }
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pumpAndSettle();
    expect(form.transferCredit, 2035);
    expect(form.customTransferAmounts, isTrue);
    await tester.runAsync(() async {
      await quote('RUB', 0.01);
      await waitForCredit(form, 2000);
    });
    expect(form.transferCredit, 2035);
    await save(tester, form, context);

    final saved = (await tester.runAsync(
      () => TransactionService.instance.getTransactions().first,
    ))!.single;
    expect((saved.value, saved.valueInDestiny), (20, 2035));
    final reopened = TransactionFormController(transactionToEdit: saved)
      ..initialize();
    addTearDown(reopened.dispose);
    expect((reopened.transferDebit, reopened.transferCredit), (20, 2035));
  });

  testWidgets(
    'both foreign quotes are required and the last preview is saved',
    (tester) async {
      final form = (await tester.runAsync(() async {
        await quote('JPY', 0.01);
        return transfer('ruble', 'yen');
      }))!;
      final context = await mount(tester, form);
      expect(form.transferCredit, isNull);
      await tester.runAsync(() => form.submitForm(context));
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(() => db.select(db.transactions).get()),
        isEmpty,
      );

      await tester.runAsync(() async {
        await quote('RUB', 0.01);
        await waitForCredit(form, 20);
        expect(form.transferRate, 1);
        await quote('RUB', 0.0105);
        await waitForCredit(form, 21);
      });
      await tester.pumpAndSettle();
      final credit = find.descendant(
        of: find.byKey(form.dualLegBottomCardKey),
        matching: find.byWidgetPredicate(
          (w) =>
              w is CurrencyDisplayer &&
              w.currency?.code == 'JPY' &&
              w.amountToConvert == 21,
        ),
      );
      expect(credit, findsOneWidget);
      await save(tester, form, context);
      final saved = (await tester.runAsync(
        () => db.select(db.transactions).getSingle(),
      ))!;
      expect((saved.value, saved.valueInDestiny), (20, 21));
    },
  );

  testWidgets(
    'a reversed transfer uses the destination precision after re-entry',
    (tester) async {
      final form = (await tester.runAsync(() async {
        await quote('KWD', 3);
        final form = await transfer('three', 'euro');
        await waitForCredit(form, 60);
        form.toggleDualLegFlowDirection();
        form.applyTransferSourceAmount(1);
        await waitForCredit(form, 0.333);
        form.applyTransferSourceAmount(2);
        return form;
      }))!;
      final context = await mount(tester, form);
      expect(form.transferCredit, 0.667);
      await save(tester, form, context);
      final saved = (await tester.runAsync(
        () => db.select(db.transactions).getSingle(),
      ))!;
      expect(
        (
          saved.accountID,
          saved.receivingAccountID,
          saved.value,
          saved.valueInDestiny,
        ),
        ('euro', 'three', 2, 0.667),
      );
    },
  );

  testWidgets('a same-currency transfer needs no quotes', (tester) async {
    final form = (await tester.runAsync(() => transfer('euro', 'spare')))!;
    final context = await mount(tester, form);
    expect(form.transferCredit, 20);
    await save(tester, form, context);
    final saved = (await tester.runAsync(
      () => db.select(db.transactions).getSingle(),
    ))!;
    expect((saved.value, saved.valueInDestiny), (20, null));
  });
}
