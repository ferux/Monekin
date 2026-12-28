import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/details/account_details.dart';
import 'package:monekin/app/accounts/details/account_snapshots.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/holding.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import '../../support/isolated_app_db.dart';

void main() {
  useIsolatedAppDatabase();
  late final db = AppDB.instance;
  late final holdings = HoldingService.instance;
  late final accounts = AccountService.instance;
  final first = DateTime(2020, 1, 2, 9);
  final second = DateTime(2020, 1, 2, 15);
  final save = find.text(t.assets.holdings.snapshots.save);
  final fields = find.byWidgetPredicate(
    (widget) => widget is TextFormField && widget.validator != null,
  );

  setUpAll(() async {
    final font = FontLoader('Nunito')
      ..addFont(rootBundle.load('assets/fonts/Nunito/Nunito-Regular.ttf'));
    await font.load();
  });

  Future<Account> prepare(String id, {bool priced = false}) async {
    await accounts.insertAccount(
      AccountInDB(
        id: id,
        name: id,
        date: DateTime(2020),
        type: AccountType.investment,
        trackingMode: AccountTrackingMode.holdings,
        iniValue: 0,
        currencyId: 'EUR',
        iconId: 'wallet',
        isSaving: false,
        displayOrder: 0,
      ),
    );
    for (final name in ['AAA', if (priced) 'BBB']) {
      await db
          .into(db.securities)
          .insert(
            SecurityInDB(
              id: '$id-$name',
              name: '$id $name',
              type: SecurityType.stock,
              currencyId: 'EUR',
              currentPrice: 42,
            ),
          );
    }

    for (final date in [first, if (priced) second]) {
      await holdings.saveAccountSnapshot(
        accountId: id,
        date: date,
        cash: 120,
        positions: [
          (securityId: '$id-AAA', quantity: 2, avgCostPrice: 100),
          if (priced) (securityId: '$id-BBB', quantity: 5, avgCostPrice: 40),
        ],
        valuations: !priced
            ? null
            : {
                '$id-AAA': (
                  price: date == first ? 112.0 : 110.0,
                  rate: 1.0,
                  securityCurrency: 'EUR',
                  accountCurrency: 'EUR',
                  inferred: false,
                ),
                '$id-BBB': (
                  price: 42.0,
                  rate: 1.0,
                  securityCurrency: 'EUR',
                  accountCurrency: 'EUR',
                  inferred: false,
                ),
              },
      );
    }
    return (await accounts.getAccountById(id).first)!;
  }

  Future<void> mount(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(490, 948);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          scaffoldMessengerKey: snackbarKey,
          theme: ThemeData(
            fontFamily: 'Nunito',
            colorScheme: scheme,
            extensions: [AppColors.fromColorScheme(scheme)],
          ),
          home: page,
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int count = 1,
  }) async {
    for (var attempt = 0; attempt < 50; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().length == count) {
        await tester.pump(const Duration(milliseconds: 450));
        return;
      }
    }
    expect(finder, findsNWidgets(count));
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 3));
  }

  Future<List<AccountSnapshotWithPositions>> history(
    WidgetTester tester,
    String id,
  ) async =>
      (await tester.runAsync(() => holdings.getAccountSnapshots(id).first))!;

  Future<void> editManual(WidgetTester tester, String id) async {
    final account = (await tester.runAsync(() => prepare(id)))!;
    final original = (await history(tester, id)).single;
    await mount(tester, const Scaffold());
    unawaited(
      showPortfolioSnapshotEditor(
        navigatorKey.currentContext!,
        account: account,
        snapshotToEdit: original,
      ),
    );
    await tester.pumpAndSettle();
    expect(fields, findsNWidgets(3));
  }

  testWidgets('Update and Edit positions preserve both historical valuations', (
    tester,
  ) async {
    const id = 'priced';
    final account = (await tester.runAsync(() => prepare(id, priced: true)))!;
    final before = await history(tester, id);
    await mount(
      tester,
      AccountDetailsPage(account: account, accountIconHeroTag: null),
    );
    await tap(tester, find.text(t.assets.holdings.snapshots.update));
    await waitFor(tester, save);
    await tap(tester, save);
    await waitFor(tester, save, count: 0);
    expect((await history(tester, id)).map((s) => s.savedValue), [550, 554]);

    await tap(tester, find.byIcon(Icons.account_balance_wallet_outlined));
    final edit = find.text(t.ferux_portfolio.edit_positions);
    await waitFor(tester, edit);
    await tap(tester, edit);
    await waitFor(tester, save);
    await waitFor(tester, find.text('120'));
    await tester.enterText(fields.at(1), '3');
    await tester.pump();
    await tap(tester, save);
    expect(find.text(t.ferux_portfolio.invalid_number), findsNothing);
    await waitFor(tester, save, count: 0);

    final after = await history(tester, id);
    expect(after.map((s) => s.savedValue), [null, 550, 554]);
    expect(
      after.first.positions
          .firstWhere((p) => p.security.id == '$id-AAA')
          .quantity,
      3,
    );
    expect(after.skip(1).map((s) => s.snapshot), before.map((s) => s.snapshot));
    for (final (index, snapshot) in before.indexed) {
      expect(
        after[index + 1].positions.map((p) => p.valuation),
        unorderedEquals(snapshot.positions.map((p) => p.valuation)),
      );
    }
    await tap(
      tester,
      find.textContaining(t.assets.holdings.snapshots.history_title),
    );
    await waitFor(tester, find.text(t.ferux_portfolio.saved_value), count: 2);
    await tap(tester, find.text(t.ferux_portfolio.saved_value).last);
    expect(find.text('2 × 112 EUR'), findsOneWidget);
    await close(tester);
  });

  for (final decimal in [',', '.']) {
    testWidgets('cash, units and average cost share the $decimal parser', (
      tester,
    ) async {
      final id = 'decimal-$decimal';
      await editManual(tester, id);
      for (final (index, value) in [
        '120${decimal}5',
        '1${decimal}5',
        '42${decimal}5',
      ].indexed) {
        await tester.enterText(fields.at(index), value);
        await tester.pump();
      }
      final amounts = tester
          .widgetList<CurrencyDisplayer>(find.byType(CurrencyDisplayer))
          .map((widget) => widget.amountToConvert);
      expect(amounts, containsAll([120.5, 63.75, 184.25]));

      await tap(tester, save);
      await waitFor(tester, save, count: 0);
      final saved = (await history(tester, id)).single;
      expect(saved.cash, 120.5);
      expect(saved.positions.single.quantity, 1.5);
      expect(saved.positions.single.avgCostPrice, 42.5);
      await close(tester);
    });
  }

  testWidgets(
    'invalid or non-finite fields cannot overwrite a manual snapshot',
    (tester) async {
      const id = 'invalid';
      await editManual(tester, id);
      for (final (index, value) in ['bad', 'NaN', '1e999'].indexed) {
        await tester.enterText(fields.at(index), value);
        await tester.pump();
      }
      await tap(tester, save);
      expect(find.text(t.ferux_portfolio.invalid_number), findsNWidgets(3));
      final saved = (await history(tester, id)).single;
      expect(saved.cash, 120);
      expect(saved.positions.single.quantity, 2);
      expect(saved.positions.single.avgCostPrice, 100);
      await close(tester);
    },
  );

  for (final cash in [0, -20]) {
    testWidgets('cash $cash and intentional removal of the final position', (
      tester,
    ) async {
      final id = 'empty-$cash';
      await editManual(tester, id);
      await tester.enterText(fields.first, '$cash');
      await tester.pump();
      await tap(tester, find.byIcon(Icons.delete_outline_rounded));
      await tap(tester, save);
      await waitFor(tester, save, count: 0);
      final saved = (await history(tester, id)).single;
      expect(saved.cash, cash);
      expect(saved.positions, isEmpty);
      await close(tester);
    });
  }
}
