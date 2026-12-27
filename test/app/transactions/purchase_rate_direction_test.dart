import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/settings/widgets/purchase_rate_selector.dart';
import 'package:monekin/app/transactions/form/dialogs/amount_selector.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_dual_leg_amount_section.dart';
import 'package:monekin/app/transactions/widgets/transaction_rate.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction_exchange.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:provider/provider.dart';

import '../../support/isolated_app_db.dart';
import 'transaction_groups_test.dart' show expense, showBody, tile;

void main() {
  useIsolatedAppDatabase();

  Future<void> saveNote(
    WidgetTester tester,
    TransactionFormController form,
  ) async {
    addTearDown(form.dispose);

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          scaffoldMessengerKey: snackbarKey,
          home: const Scaffold(),
        ),
      ),
    );
    const key = ValueKey('edit-note');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(key: key)),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byKey(key));
    form.notesController.text = 'Paid';
    await tester.runAsync(() => form.submitForm(context));
    await tester.pumpAndSettle();
  }

  testWidgets('a legacy equal credit is displayed and kept on a note edit', (
    tester,
  ) async {
    final db = AppDB.instance;
    final service = TransactionService.instance;
    final wallet = expense('Wallet', 1).account;
    final form = (await tester.runAsync(() async {
      for (final code in ['USD', 'EUR']) {
        await db
            .into(db.accounts)
            .insert(wallet.copyWith(id: code, name: code, currencyId: code));
      }
      await db
          .into(db.exchangeRates)
          .insert(
            ExchangeRateInDB(
              id: 'eur-rate',
              currencyCode: 'EUR',
              date: DateTime(2026, 1),
              exchangeRate: 1 / 0.9,
            ),
          );
      await service.insertTransaction(
        TransactionInDB(
          id: 'legacy',
          type: TransactionType.transfer,
          date: DateTime(2026, 2),
          accountID: 'USD',
          receivingAccountID: 'EUR',
          value: 100,
          isHidden: false,
        ),
      );
      final transfer = (await service.getTransactionById('legacy').first)!;
      expect(transfer.exchange!.received, 100);
      return TransactionFormController(transactionToEdit: transfer)
        ..initialize();
    }))!;

    expect(form.customTransferAmounts, isTrue);
    expect(form.valueInDestinyToNumber, 100);
    await saveNote(tester, form);

    final saved = (await tester.runAsync(
      () => service.getTransactionById('legacy').first,
    ))!;
    expect(
      (saved.notes, saved.value, saved.transferCredit),
      ('Paid', 100, 100),
    );
    expect(saved.valueInDestiny, form.transactionToEdit!.valueInDestiny);
  });

  for (final reversed in [false, true]) {
    for (final top in [true, false]) {
      test(
        'returning to Transfer checks both currencies (reverse=$reversed, top=$top)',
        () {
          final wallet = expense('Wallet', 1).account;
          final euro = Currency(code: 'EUR', name: 'Euro', symbol: '€');
          final yen = Currency(
            code: 'JPY',
            name: 'Yen',
            symbol: '¥',
            decimalPlaces: 0,
          );
          final form = TransactionFormController()
            ..transactionType = TransactionType.transfer
            ..fromAccount = wallet
            ..transferAccount = Account.fromDB(
              wallet.copyWith(id: 'euro', currencyId: 'EUR'),
              euro,
            );
          addTearDown(form.dispose);
          if (reversed) form.toggleDualLegFlowDirection();
          form
            ..setCustomTransferAmounts(true)
            ..applyTransferSourceAmount(90)
            ..applyTransferDestinationAmount(100, defaultDestinationAmount: 99)
            ..onTransactionTypeChanged(TransactionType.income);

          final change = top ? form.setFromAccount : form.setTransferAccount;
          change(null);
          change(
            Account.fromDB(wallet.copyWith(id: 'yen', currencyId: 'JPY'), yen),
          );
          form.onTransactionTypeChanged(TransactionType.transfer);
          final sourceChanged = top != reversed;
          expect(form.transactionValue, sourceChanged ? 0 : 90);
          expect(form.valueInDestinyToNumber, sourceChanged ? 100 : null);
        },
      );
    }
  }

  test(
    'a same-currency account change keeps the credit pinned across tabs',
    () {
      final wallet = expense('Wallet', 1).account;
      final form = TransactionFormController()
        ..transactionType = TransactionType.transfer
        ..fromAccount = wallet
        ..transferAccount = Account.fromDB(
          wallet.copyWith(id: 'other'),
          wallet.currency,
        )
        ..setCustomTransferAmounts(true)
        ..applyTransferSourceAmount(20)
        ..applyTransferDestinationAmount(19, defaultDestinationAmount: 20)
        ..onTransactionTypeChanged(TransactionType.expense)
        ..setFromAccount(
          Account.fromDB(wallet.copyWith(id: 'new'), wallet.currency),
        )
        ..onTransactionTypeChanged(TransactionType.transfer)
        ..applyTransferSourceAmount(25);
      addTearDown(form.dispose);
      expect(form.valueInDestinyToNumber, 19);
    },
  );

  testWidgets(
    'a notes edit preserves both transfer amounts after a precision change',
    (tester) async {
      final db = AppDB.instance;
      final service = TransactionService.instance;
      final wallet = expense('Wallet', 1).account;
      final form = (await tester.runAsync(() async {
        for (final code in ['SRC', 'DST']) {
          await db
              .into(db.currencies)
              .insert(
                Currency(
                  code: code,
                  symbol: code,
                  name: code,
                  decimalPlaces: 2,
                ),
              );
          await db
              .into(db.accounts)
              .insert(wallet.copyWith(id: code, name: code, currencyId: code));
        }
        await service.insertTransaction(
          TransactionInDB(
            id: 'precise',
            type: TransactionType.transfer,
            date: DateTime(2026, 1),
            accountID: 'SRC',
            receivingAccountID: 'DST',
            value: 10.25,
            valueInDestiny: 9.75,
            isHidden: false,
          ),
        );
        await db.customStatement(
          "UPDATE currencies SET decimalPlaces = 0 WHERE code IN ('SRC', 'DST')",
        );
        final saved = (await service.getTransactionById('precise').first)!;
        expect(saved.receivingAccount!.currency.decimalPlaces, 0);
        return TransactionFormController(transactionToEdit: saved)
          ..initialize();
      }))!;
      await saveNote(tester, form);

      final updated = (await tester.runAsync(
        () => service.getTransactionById('precise').first,
      ))!;
      expect(
        (updated.notes, updated.value, updated.valueInDestiny),
        ('Paid', 10.25, 9.75),
      );
    },
  );

  test('only a change of receiving currency releases the pinned credit', () {
    final wallet = expense('Wallet', 1).account;
    final yen = Currency(
      code: 'JPY',
      name: 'Yen',
      symbol: '¥',
      decimalPlaces: 0,
    );
    final recipient = Account.fromDB(
      wallet.copyWith(id: 'yen', currencyId: 'JPY'),
      yen,
    );
    final form = TransactionFormController()
      ..transactionType = TransactionType.transfer
      ..fromAccount = wallet
      ..transferAccount = recipient
      ..setCustomTransferAmounts(true)
      ..applyTransferDestinationAmount(150, defaultDestinationAmount: 150);
    addTearDown(form.dispose);

    form.setTransferAccount(
      Account.fromDB(recipient.copyWith(id: 'yen2'), yen),
    );
    expect(form.valueInDestinyToNumber, 150);
    form.setTransferAccount(wallet);
    expect(form.valueInDestinyToNumber, isNull);

    form.toggleDualLegFlowDirection();
    form.setFromAccount(recipient);
    form.applyTransferDestinationAmount(150, defaultDestinationAmount: 150);
    form.setTransferAccount(recipient);
    expect(form.valueInDestinyToNumber, 150);
    form.setFromAccount(wallet);
    expect(form.valueInDestinyToNumber, isNull);
  });

  testWidgets('the keypad preserves suggested and typed bitcoin amounts', (
    tester,
  ) async {
    final bitcoin = Currency(
      name: 'Bitcoin',
      symbol: '₿',
      code: 'BTC',
      decimalPlaces: 6,
    );
    final credits = <double>[];
    await showBody(
      tester,
      SizedBox(
        height: 620,
        child: AmountSelector(
          title: 'Credit',
          currency: bitcoin,
          initialAmount: 0.012345,
          onSubmit: credits.add,
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.longPress(find.byIcon(Icons.backspace_outlined));
    for (final digit in '.001234'.split('')) {
      await tester.tap(find.text(digit));
      await tester.pump();
    }
    await tester.tap(find.byIcon(Icons.check_rounded));
    expect(credits, [0.012345, 0.001234]);
  });

  testWidgets(
    'the private calculator hides expressions and rejects sub-yen credits',
    (tester) async {
      final privacy = PrivateModeService.instance;
      privacy.setPrivateMode(true);
      addTearDown(() => privacy.setPrivateMode(false));
      final credits = <double>[];
      await showBody(
        tester,
        SizedBox(
          height: 620,
          child: AmountSelector(
            title: 'Credit',
            initialAmount: 2,
            onSubmit: credits.add,
            currency: Currency(
              code: 'JPY',
              name: 'Yen',
              symbol: '¥',
              decimalPlaces: 0,
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.calculate_rounded));
      await tester.pumpAndSettle();
      for (final key in ['÷', '5']) {
        await tester.tap(find.text(key));
        await tester.pumpAndSettle();
      }
      final excluded = find.byType(ExcludeSemantics);
      expect(
        find.ancestor(of: find.text('2÷5'), matching: excluded),
        findsWidgets,
      );
      expect(
        find.descendant(of: find.byType(CurrencyDisplayer), matching: excluded),
        findsWidgets,
      );

      await tester.tap(find.byIcon(Icons.check_rounded));
      expect(credits, isEmpty);
    },
  );

  test('a manual credit uses the receiving currency precision', () {
    final wallet = expense('Wallet', 1).account;
    final bitcoin = Currency(
      name: 'Bitcoin',
      symbol: '₿',
      code: 'BTC',
      decimalPlaces: 6,
    );
    final form = TransactionFormController()
      ..transactionType = TransactionType.transfer
      ..fromAccount = wallet
      ..transferAccount = Account.fromDB(
        wallet.copyWith(id: 'btc', currencyId: 'BTC'),
        bitcoin,
      )
      ..setCustomTransferAmounts(true)
      ..applyTransferDestinationAmount(
        0.001234,
        defaultDestinationAmount: 0.001234,
      )
      ..applyTransferSourceAmount(20);
    addTearDown(form.dispose);
    expect(form.valueInDestinyToNumber, 0.001234);
  });

  testWidgets(
    'a confirmed custom credit stays fixed and both amounts are private',
    (tester) async {
      final privacy = PrivateModeService.instance;
      privacy.setPrivateMode(true);
      addTearDown(() => privacy.setPrivateMode(false));
      final wallet = expense('Wallet', 1).account;
      final yen = Currency(
        code: 'JPY',
        name: 'Yen',
        symbol: '¥',
        decimalPlaces: 0,
      );
      final form = TransactionFormController()
        ..transactionType = TransactionType.transfer
        ..fromAccount = wallet
        ..transferAccount = Account.fromDB(
          wallet.copyWith(id: 'yen', currencyId: 'JPY'),
          yen,
        )
        ..setCustomTransferAmounts(true)
        ..applyTransferSourceAmount(1)
        ..applyTransferDestinationAmount(150, defaultDestinationAmount: 150)
        ..applyTransferSourceAmount(2);
      addTearDown(form.dispose);
      expect(form.valueInDestinyToNumber, 150);

      await showBody(
        tester,
        ChangeNotifierProvider.value(
          value: form,
          child: const TransactionFormDualLegAmountSection(),
        ),
      );
      for (final amount in [2.0, 150.0]) {
        final field = find.byWidgetPredicate(
          (w) => w is CurrencyDisplayer && w.amountToConvert == amount,
        );
        expect(
          find.descendant(of: field, matching: find.byType(ImageFiltered)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: field, matching: find.byType(ExcludeSemantics)),
          findsWidgets,
        );
      }
      expect(find.text('1 USD = 75.00 JPY'), findsOneWidget);
      form.setCustomTransferAmounts(false);
      expect(form.valueInDestinyToNumber, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'the transfer editor follows actual amounts and account reversal',
    (tester) async {
      final account = expense('Wallet', 1).account;
      final euro = Currency(code: 'EUR', name: 'Euro', symbol: '€');
      final other = Account.fromDB(
        account.copyWith(id: 'euro', currencyId: 'EUR'),
        euro,
      );
      final form = TransactionFormController()
        ..transactionType = TransactionType.transfer
        ..fromAccount = account
        ..transferAccount = other
        ..setCustomTransferAmounts(true)
        ..applyTransferSourceAmount(100)
        ..applyTransferDestinationAmount(90, defaultDestinationAmount: 100);
      addTearDown(form.dispose);
      await showBody(
        tester,
        ChangeNotifierProvider.value(
          value: form,
          child: const TransactionFormDualLegAmountSection(),
        ),
      );
      expect(find.text('1 USD = 0.90 EUR'), findsOneWidget);
      form.toggleDualLegFlowDirection();
      expect(form.transactionValue, 0);
      form.applyTransferSourceAmount(100);
      form.applyTransferDestinationAmount(110, defaultDestinationAmount: 100);
      await tester.pumpAndSettle();
      expect(find.text('1 EUR = 1.10 USD'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('private mode hides amounts and rates on the first frame', (
    tester,
  ) async {
    final privacy = PrivateModeService.instance;
    privacy.setPrivateMode(true);
    addTearDown(() => privacy.setPrivateMode(false));
    final payment = expense('Cafe', 11)
      ..purchaseReceipt = PurchaseReceipt(
        amount: 10,
        currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
        estimatedCharge: false,
      );

    await tester.pumpWidget(
      MaterialApp(home: TransactionRate(payment.exchange!)),
    );
    final rate = find.text('1 EUR = 1.10 USD');
    expect(
      find.ancestor(of: rate, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: rate, matching: find.byType(ExcludeSemantics)),
      findsWidgets,
    );
  });

  testWidgets(
    'a switch updates the ledger and detail rate and survives reload',
    (tester) async {
      final coffee = expense('Caffè Roma', 11)
        ..purchaseReceipt = PurchaseReceipt(
          amount: 10,
          currency: Currency(code: 'EUR', name: 'Euro', symbol: '€'),
          estimatedCharge: false,
        );
      final settings = UserSettingService.instance;
      final euro = coffee.purchaseReceipt!.currency;
      final transfer = MoneyTransaction(
        id: 'transfer',
        type: TransactionType.transfer,
        title: 'Between accounts',
        date: coffee.date,
        value: 100,
        valueInDestiny: 90,
        account: coffee.account,
        accountCurrency: coffee.account.currency,
        receivingAccount: coffee.account.copyWith(id: 'eu', currencyId: 'EUR'),
        receivingAccountCurrency: euro,
        currentValueInPreferredCurrency: 123,
        isHidden: false,
        tags: const [],
      );
      await showBody(
        tester,
        Column(
          children: [
            const PurchaseRateSelector(),
            tile(coffee),
            TransactionRate(coffee.exchange!),
            tile(transfer),
            TransactionRate(transfer.exchange!),
          ],
        ),
        scale: 1.3,
      );

      Future<void> select(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.runAsync(
          () => AppDB.instance.customSelect('SELECT 1').get(),
        );
        await tester.pumpAndSettle();
      }

      expect(find.text('1 EUR = 1.10 USD'), findsNWidgets(2));
      expect(find.text('1 USD = 0.90 EUR'), findsNWidgets(2));
      await select('Indirect');
      expect(find.text('1 EUR = 1.111111 USD'), findsNWidgets(2));
      expect(find.text('90.00\u00a0EUR'), findsOneWidget);
      expect(find.text('1 USD = 0.909091 EUR'), findsNWidgets(2));
      expect(find.text('10.00\u00a0EUR'), findsOneWidget);
      expect(coffee.value, -11);

      await tester.runAsync(settings.initializeGlobalStateMap);
      expect(
        settings.exchangeRateDirection.value,
        ExchangeRateDirection.indirect,
      );
      await select('Direct');
      expect(find.text('1 EUR = 1.10 USD'), findsNWidgets(2));
    },
  );

  test(
    'restoring a database without a direction restores direct display',
    () async {
      final settings = UserSettingService.instance;
      await settings.setExchangeRateDirection(ExchangeRateDirection.indirect);
      await AppDB.instance.customStatement(
        "DELETE FROM ferux_settings WHERE key = 'purchaseRateDirection'",
      );

      await settings.initializeGlobalStateMap();
      expect(
        settings.exchangeRateDirection.value,
        ExchangeRateDirection.direct,
      );
    },
  );
}
