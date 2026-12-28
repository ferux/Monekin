import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/tags/tags_selector.modal.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_controller.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_details_sections.dart';
import 'package:monekin/app/transactions/form/widgets/transaction_form_security_trade_section.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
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
  late final service = TransactionService.instance;
  late final holdings = HoldingService.instance;
  final today = DateTime.now().subtract(const Duration(minutes: 1));

  Future<Account> prepareBroker(
    String id, {
    AccountTrackingMode mode = AccountTrackingMode.transactions,
    String securityCurrency = 'USD',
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
            trackingMode: mode,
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
            currencyId: securityCurrency,
            currentPrice: 10,
          ),
        );

    return (await AccountService.instance.getAccountById(id).first)!;
  }

  Future<TransactionFormController> loadEditor(MoneyTransaction row) async {
    final editor = TransactionFormController(transactionToEdit: row);
    final loaded = Completer<void>();
    editor.addListener(() {
      if (!loaded.isCompleted &&
          editor.securityCurrency != null &&
          (editor.securityTradeIsBuy ||
              editor.securityTradeAvailableUnits != null)) {
        loaded.complete();
      }
    });
    editor.initialize();
    await loaded.future.timeout(const Duration(seconds: 5));
    return editor;
  }

  Future<TransactionFormController> editSale(
    String id,
    DateTime saleDate, {
    double bought = 2,
    double sold = 2,
    double? previousSale,
    TransactionStatus status = TransactionStatus.reconciled,
  }) async {
    await prepareBroker(id);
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
              status: tradeId == id ? status : TransactionStatus.reconciled,
              isHidden: false,
            ),
          );
    }

    final sale = (await service.getTransactionById(id).first)!;
    return loadEditor(sale);
  }

  Future<BuildContext> mountEditor(WidgetTester tester, {Widget? body}) async {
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
    const key = ValueKey('edit-sale');
    unawaited(
      rootNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(key: key, body: body),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byKey(key));
  }

  Future<Tag> createTag(String name) async {
    final tag = Tag(id: name, name: name, color: '#237856');
    await TagService.instance.insertTag(tag);
    return tag;
  }

  for (final (cost, private) in [(50.0, false), (0.0, true)]) {
    testWidgets(
      'opening position with cost $cost preserves its cash and tags',
      (tester) async {
        final id = 'opening-$cost';
        final privacy = PrivateModeService.instance;
        privacy.setPrivateMode(private);
        addTearDown(() => privacy.setPrivateMode(false));
        final editor = (await tester.runAsync(() async {
          final account = await prepareBroker(
            id,
            mode: AccountTrackingMode.holdings,
            securityCurrency: 'EUR',
          );
          await holdings.saveAccountSnapshot(
            accountId: id,
            date: today.subtract(const Duration(days: 1)),
            cash: 120,
            positions: [(securityId: id, quantity: 3.0, avgCostPrice: cost)],
          );
          await db.transaction(() async {
            await holdings.convertTrackingMode(
              accountId: id,
              to: AccountTrackingMode.transactions,
              date: today,
              snapshotCash: 120,
              anchorTradeTitle: 'Opening',
            );
            await AccountService.instance.updateAccount(
              account.copyWith(trackingMode: AccountTrackingMode.transactions),
            );
          });
          final opening = await (db.select(
            db.transactions,
          )..where((row) => row.accountID.equals(id))).getSingle();
          final tag = await createTag('anchor-$cost');
          await TagService.instance.linkTagsToTransaction(
            transactionId: opening.id,
            tagIds: [tag.id],
          );
          await service.insertTransaction(
            TransactionInDB(
              id: 'later-$cost',
              accountID: id,
              date: today.add(const Duration(seconds: 1)),
              type: TransactionType.investment,
              quantity: 1,
              pricePerUnit: 10,
              value: -10,
              securityID: id,
              isHidden: false,
            ),
          );
          final row = (await service.getTransactionById(opening.id).first)!;
          return loadEditor(row);
        }))!;
        addTearDown(editor.dispose);
        expect(editor.isOpeningPosition, isTrue);
        expect(editor.securityTradeIsBuy, isTrue);
        expect(editor.securityTradeCashAmount, 0);
        final context = await mountEditor(
          tester,
          body: ChangeNotifierProvider.value(
            value: editor,
            child: Form(
              key: editor.formKey,
              child: const SingleChildScrollView(
                child: Column(
                  children: [
                    TransactionFormSecurityTradeSection(),
                    TransactionFormDetailsSections(),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(find.text(t.assets.holdings.opening_position), findsOneWidget);
        expect(find.text(t.assets.holdings.cash_movement), findsOneWidget);
        expect(find.text(t.assets.holdings.sell), findsNothing);
        final cash = find.byWidgetPredicate(
          (w) =>
              w is CurrencyDisplayer &&
              w.currency?.code == 'USD' &&
              w.amountToConvert == 0,
        );
        expect(cash, findsOneWidget);
        expect(
          find.descendant(of: cash, matching: find.byType(ExcludeSemantics)),
          private ? findsWidgets : findsNothing,
        );
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextFormField && w.controller == editor.notesController,
          ),
          'Initial holding',
        );
        await tester.runAsync(() => editor.onSavePressed(context));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final row = (await service
              .getTransactionById(editor.transactionToEdit!.id)
              .first)!;
          expect(
            (row.notes, row.quantity, row.pricePerUnit, row.value),
            ('Initial holding', 3, cost, 0),
          );
          expect(row.tags.single.id, 'anchor-$cost');
          expect((await holdings.getHolding(id, id).first)!.quantity, 4);
          final reopened = TransactionFormController(transactionToEdit: row)
            ..initialize();
          addTearDown(reopened.dispose);
          expect(reopened.notesController.text, 'Initial holding');
        });
      },
    );
  }

  testWidgets(
    'new trades and their tags roll back together on insert failure',
    (tester) async {
      const id = 'tagged-buy';
      final tag = (await tester.runAsync(() => createTag('buy-tag')))!;
      final editor = (await tester.runAsync(() async {
        final account = await prepareBroker(id);
        final security = await (db.select(
          db.securities,
        )..where((row) => row.id.equals(id))).getSingle();
        final editor = TransactionFormController(
          mode: TransactionType.investment,
          fromAccount: account,
          security: security,
        )..initialize();
        editor.quantityController.text = '2';
        await db.customStatement('''
        CREATE TRIGGER reject_tag_insert BEFORE INSERT ON transactionTags
        BEGIN SELECT RAISE(ABORT, 'reject tag'); END
      ''');
        return editor;
      }))!;
      addTearDown(editor.dispose);
      final context = await mountEditor(tester);
      final picker = editor.openTagPicker(context);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() => db.customSelect('SELECT 1').get());
      await tester.pump();
      Navigator.of(tester.element(find.byType(TagSelector))).pop(
        TagSelectorResult(selectedTags: [tag], explicitlyRemovedTags: const []),
      );
      await tester.pumpAndSettle();
      await picker;
      expect(editor.tags.single.id, tag.id);
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      expect(find.text(t.transaction.list.write_failed), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          await (db.select(
            db.transactions,
          )..where((row) => row.accountID.equals(id))).get(),
          isEmpty,
        );
        expect(await holdings.getHolding(id, id).first, isNull);
        await db.customStatement('DROP TRIGGER reject_tag_insert');
      });
      snackbarKey.currentState!.removeCurrentSnackBar();
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final row = await (db.select(
          db.transactions,
        )..where((row) => row.accountID.equals(id))).getSingle();
        final saved = (await service.getTransactionById(row.id).first)!;
        expect(
          (saved.quantity, saved.value, saved.tags.single.id),
          (2, -20, tag.id),
        );
        expect((await holdings.getHolding(id, id).first)!.quantity, 2);
      });
    },
  );

  testWidgets(
    'editing a sale rolls back the amount, position and tag together',
    (tester) async {
      const id = 'tagged-sale';
      final editor = (await tester.runAsync(() async {
        final original = await editSale(id, today, bought: 5, sold: 2);
        original.dispose();
        final tag = await createTag('sale-tag');
        await TagService.instance.linkTagsToTransaction(
          transactionId: id,
          tagIds: [tag.id],
        );
        await db.customStatement('''
        CREATE TRIGGER reject_tag_delete BEFORE DELETE ON transactionTags
        BEGIN SELECT RAISE(ABORT, 'reject tag'); END
      ''');
        final row = (await service.getTransactionById(id).first)!;
        return loadEditor(row);
      }))!;
      addTearDown(editor.dispose);
      final context = await mountEditor(tester);
      editor.removeTag(editor.tags.single);
      editor.quantityController.text = '3';
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      expect(find.text(t.transaction.list.write_failed), findsOneWidget);
      await tester.runAsync(() async {
        final row = (await service.getTransactionById(id).first)!;
        expect(
          (row.quantity, row.value, row.tags.single.id),
          (-2, 20, 'sale-tag'),
        );
        expect((await holdings.getHolding(id, id).first)!.quantity, 3);
        await db.customStatement('DROP TRIGGER reject_tag_delete');
      });

      snackbarKey.currentState!.removeCurrentSnackBar();
      editor.quantityController.text = '6';
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      expect(find.text(t.assets.holdings.not_enough_units), findsOneWidget);
      await tester.runAsync(() async {
        final row = (await service.getTransactionById(id).first)!;
        expect(
          (row.quantity, row.value, row.tags.single.id),
          (-2, 20, 'sale-tag'),
        );
        expect((await holdings.getHolding(id, id).first)!.quantity, 3);
      });

      snackbarKey.currentState!.removeCurrentSnackBar();
      editor.quantityController.text = '3';
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final row = (await service.getTransactionById(id).first)!;
        expect((row.quantity, row.value), (-3, 30));
        expect(row.tags, isEmpty);
        expect((await holdings.getHolding(id, id).first)!.quantity, 2);
      });
    },
  );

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

  for (final status in [
    TransactionStatus.unreconciled,
    TransactionStatus.reconciled,
  ]) {
    testWidgets('a note preserves a restored future sale ($status)', (
      tester,
    ) async {
      final id = 'future-note-${status.name}';
      final date = today.add(const Duration(days: 2));
      final editor = (await tester.runAsync(
        () => editSale(id, date, status: status),
      ))!;
      addTearDown(editor.dispose);
      final context = await mountEditor(tester);
      expect(editor.effectiveStatus, status);

      editor.notesController.text = 'Keep the original sale';
      await tester.runAsync(() => editor.submitForm(context));
      await tester.pumpAndSettle();

      final saved = (await tester.runAsync(
        () => service.getTransactionById(id).first,
      ))!;
      expect(saved.notes, 'Keep the original sale');
      expect(saved.status, status);
      expect((saved.date, saved.quantity, saved.value), (date, -2, 20));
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
