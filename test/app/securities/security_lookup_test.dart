import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/balance_currency_form_field.dart';
import 'package:monekin/app/securities/widgets/security_form_sheet.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';
import 'package:monekin/core/services/market_data/market_data_service.dart';
import 'package:monekin/core/services/market_data/stock_exchange.enum.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class _Markets extends Fake implements MarketDataService {
  final firstPrice = Completer<MarketQuote?>();
  final secondPrice = Completer<MarketQuote?>();
  final queries = <(String, StockExchange)>[];

  @override
  Stream<List<MarketSearchResult>> search(
    String query, {
    StockExchange exchange = StockExchange.all,
    int limit = 16,
  }) async* {
    queries.add((query, exchange));
    yield [
      MarketSearchResult(
        name: 'Stock $query',
        symbol: '$query.ME',
        quoteType: 'EQUITY',
        exchangeName: 'MOEX',
        currencyCode: 'RUB',
      ),
    ];
  }

  @override
  Future<MarketQuote?> getQuote(String symbol) async {
    if (symbol == 'FIRST.ME') return firstPrice.future;
    if (symbol == 'SECOND.ME') return secondPrice.future;
    return null;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'Monekin',
      packageName: 'com.ferux.monekin',
      version: '11.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    directory = await Directory.systemTemp.createTemp('monekin-security-test-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return directory.path;
      }
      throw MissingPluginException();
    });
    expect((await getApplicationDocumentsDirectory()).path, directory.path);
    await UserSettingService.instance.setItem(
      SettingKey.preferredCurrency,
      'EUR',
    );
  });

  tearDownAll(() async {
    await AppDB.instance.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  AmountAndCurrencyFormField price(WidgetTester tester) =>
      tester.widget(find.byType(AmountAndCurrencyFormField));

  Future<void> enterPrice(WidgetTester tester) async {
    final controller = price(tester).amountController;
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) => widget is TextFormField && widget.controller == controller,
      ),
      '279',
    );
  }

  Future<void> lookup(WidgetTester tester, Finder field, String text) async {
    await tester.enterText(field, text);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('Stock $text'), findsOneWidget);
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 50 && !condition(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(condition(), isTrue);
  }

  Future<void> openEditor(WidgetTester tester, _Markets markets) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final colors = ColorScheme.fromSeed(seedColor: Colors.blue);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          theme: ThemeData(
            colorScheme: colors,
            extensions: [AppColors.fromColorScheme(colors)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showSecurityFormSheet(context, marketData: markets),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await pumpUntil(tester, () => price(tester).currency != null);
  }

  testWidgets('lookup follows name, ticker and market, ignoring late quotes', (
    tester,
  ) async {
    final markets = _Markets();
    await openEditor(tester, markets);
    final fields = find.byType(TextFormField);
    final name = fields.first;
    final ticker = fields.at(1);

    await lookup(tester, name, 'FIRST');
    await tester.tap(find.byType(DropdownButtonFormField<StockExchange>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.ferux_markets.venues['moex']!).last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(markets.queries.last, ('FIRST', StockExchange.moex));
    await tester.tap(find.text('Stock FIRST'));
    await tester.pump();
    expect(tester.widget<TextFormField>(ticker).controller!.text, 'FIRST.ME');

    await lookup(tester, ticker, 'SECOND');
    await tester.tap(find.text('Stock SECOND'));
    markets.secondPrice.complete(
      const MarketQuote(symbol: 'SECOND.ME', currencyCode: 'RUB', price: 37.25),
    );
    await pumpUntil(
      tester,
      () => price(tester).amountController.text.isNotEmpty,
    );
    markets.firstPrice.complete(
      const MarketQuote(symbol: 'FIRST.ME', currencyCode: 'USD', price: 99),
    );
    await tester.pumpAndSettle();
    expect(price(tester).currency!.code, 'RUB');
    expect(price(tester).amountController.text, '37.25');

    await lookup(tester, ticker, 'MISSING');
    await tester.tap(find.text('Stock MISSING'));
    final manualPrice = find.text(t.ferux_markets.manual_price);
    await pumpUntil(tester, () => manualPrice.evaluate().isNotEmpty);
    expect(price(tester).amountController.text, isEmpty);
    expect(price(tester).currency!.code, 'RUB');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('renaming a selected stock keeps its pending quote', (
    tester,
  ) async {
    final markets = _Markets();
    await openEditor(tester, markets);
    final fields = find.byType(TextFormField);
    final name = fields.first;
    await lookup(tester, name, 'FIRST');
    await tester.tap(find.text('Stock FIRST'));
    await tester.pump();

    await lookup(tester, name, 'Renamed');
    markets.firstPrice.complete(
      const MarketQuote(symbol: 'FIRST.ME', currencyCode: 'RUB', price: 271),
    );
    await pumpUntil(
      tester,
      () => price(tester).amountController.text.isNotEmpty,
    );
    expect(tester.widget<TextFormField>(name).controller!.text, 'Renamed');
    expect(
      tester.widget<TextFormField>(fields.at(1)).controller!.text,
      'FIRST.ME',
    );
    expect(price(tester).amountController.text, '271');
    expect(price(tester).currency!.code, 'RUB');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('choosing a replacement by name ignores the first quote', (
    tester,
  ) async {
    final markets = _Markets();
    await openEditor(tester, markets);
    final name = find.byType(TextFormField).first;
    for (final symbol in ['FIRST', 'SECOND']) {
      await lookup(tester, name, symbol);
      await tester.tap(find.text('Stock $symbol'));
      await tester.pump();
    }

    markets.firstPrice.complete(
      const MarketQuote(symbol: 'FIRST.ME', currencyCode: 'USD', price: 99),
    );
    await tester.pump();
    expect(price(tester).amountController.text, isEmpty);
    expect(price(tester).currency!.code, 'EUR');
    markets.secondPrice.complete(
      const MarketQuote(symbol: 'SECOND.ME', currencyCode: 'RUB', price: 37.25),
    );
    await pumpUntil(
      tester,
      () => price(tester).amountController.text.isNotEmpty,
    );
    expect(price(tester).amountController.text, '37.25');
    expect(price(tester).currency!.code, 'RUB');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  for (final byTicker in [false, true]) {
    testWidgets(
      'a different stock gets its own quote after manual input, byTicker $byTicker',
      (tester) async {
        final markets = _Markets();
        await openEditor(tester, markets);
        final fields = find.byType(TextFormField);
        await lookup(tester, fields.first, 'FIRST');
        await tester.tap(find.text('Stock FIRST'));
        await tester.pump();

        final field = price(tester);
        field.onCurrencySelected(field.currency!);
        if (byTicker) await enterPrice(tester);

        await lookup(tester, fields.at(byTicker ? 1 : 0), 'SECOND');
        await tester.tap(find.text('Stock SECOND'));
        await tester.pump();
        markets.secondPrice.complete(
          const MarketQuote(
            symbol: 'SECOND.ME',
            currencyCode: 'USD',
            price: 37,
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
        );
        markets.firstPrice.complete(
          const MarketQuote(
            symbol: 'FIRST.ME',
            currencyCode: 'RUB',
            price: 271,
          ),
        );
        await tester.pumpAndSettle();
        expect(price(tester).currency!.code, 'USD');
        expect(price(tester).amountController.text, '37');
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'reselecting the same stock keeps its manual price and currency',
    (tester) async {
      final markets = _Markets();
      await openEditor(tester, markets);
      final name = find.byType(TextFormField).first;
      await lookup(tester, name, 'FIRST');
      await tester.tap(find.text('Stock FIRST'));
      await tester.pump();

      final field = price(tester);
      field.onCurrencySelected(field.currency!);
      await enterPrice(tester);
      await lookup(tester, name, 'FIRST');
      await tester.tap(find.text('Stock FIRST'));
      await tester.pump();
      markets.firstPrice.complete(
        const MarketQuote(symbol: 'FIRST.ME', currencyCode: 'RUB', price: 271),
      );
      await pumpUntil(
        tester,
        () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      expect(price(tester).currency!.code, 'EUR');
      expect(price(tester).amountController.text, '279');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  for (final timing in ['before selection', 'while loading the quote']) {
    testWidgets(
      'price entered $timing keeps its amount and gets market currency',
      (tester) async {
        final markets = _Markets();
        await openEditor(tester, markets);
        expect(price(tester).currency!.code, 'EUR');

        if (timing == 'before selection') await enterPrice(tester);

        await lookup(tester, find.byType(TextFormField).first, 'FIRST');
        await tester.tap(find.text('Stock FIRST'));
        await tester.pump();
        if (timing == 'while loading the quote') {
          await enterPrice(tester);
        }

        markets.firstPrice.complete(
          const MarketQuote(
            symbol: 'FIRST.ME',
            currencyCode: 'RUB',
            price: 271,
          ),
        );
        await pumpUntil(tester, () => price(tester).currency!.code == 'RUB');
        expect(price(tester).amountController.text, '279');
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'preserves a manually chosen currency and rejects a different quote currency',
    (tester) async {
      final markets = _Markets();
      await openEditor(tester, markets);
      await lookup(tester, find.byType(TextFormField).first, 'FIRST');
      await tester.tap(find.text('Stock FIRST'));
      await tester.pump();

      final field = price(tester);
      expect(field.currency!.code, 'EUR');
      field.onCurrencySelected(field.currency!);
      markets.firstPrice.complete(
        const MarketQuote(symbol: 'FIRST.ME', currencyCode: 'RUB', price: 271),
      );
      final manualPrice = find.text(t.ferux_markets.manual_price);
      await pumpUntil(tester, () => manualPrice.evaluate().isNotEmpty);
      expect(price(tester).currency!.code, 'EUR');
      expect(price(tester).amountController.text, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
