import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:monekin/core/services/market_data/market_data_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/details/utils/transaction_details.utils.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/account/security_service.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/holding.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/helpers/transaction_write_error.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

void main() {
  late AppDB db;
  late HoldingService service;

  const accountId = 'acc-1';
  const securityId = 'sec-1';

  setUp(() {
    db = AppDB.forTesting(NativeDatabase.memory());
    service = HoldingService.forTesting(
      db,
      exchangeRates: ExchangeRateService.forTesting(db),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertTrade({
    required double quantity,
    required double price,
    required DateTime date,
    String account = accountId,
    String security = securityId,
    TransactionStatus? status,
    Periodicity? intervalPeriod,
  }) {
    return db
        .into(db.transactions)
        .insert(
          TransactionInDB(
            id: 'tx-${account}_${security}_${date.microsecondsSinceEpoch}_$quantity',
            status: status,
            intervalEach: intervalPeriod == null ? null : 1,
            intervalPeriod: intervalPeriod,
            date: date,
            accountID: account,
            value: -(quantity * price),
            type: TransactionType.investment,
            securityID: security,
            quantity: quantity,
            pricePerUnit: price,
            isHidden: false,
          ),
        );
  }

  Future<void> insertAccount(String id, AccountTrackingMode mode) {
    return db
        .into(db.accounts)
        .insert(
          AccountInDB(
            id: id,
            name: 'Account $id',
            iniValue: 0,
            date: DateTime(2026),
            type: AccountType.investment,
            isSaving: false,
            trackingMode: mode,
            iconId: 'wallet',
            displayOrder: 0,
            currencyId: 'USD',
          ),
        );
  }

  Future<void> insertSecurity(
    String id, {
    double currentPrice = 0,
    String currency = 'USD',
  }) {
    return db
        .into(db.securities)
        .insert(
          SecurityInDB(
            id: id,
            name: 'Security $id',
            type: SecurityType.stock,
            currencyId: currency,
            currentPrice: currentPrice,
          ),
        );
  }

  Future<void> insertHolding(
    String account,
    String security, {
    double quantity = 0,
    double avgCost = 0,
  }) {
    return db
        .into(db.holdings)
        .insert(
          HoldingInDB(
            id: 'hold-${account}_$security',
            accountID: account,
            securityID: security,
            quantity: quantity,
            avgCostPrice: avgCost,
          ),
        );
  }

  /// [HoldingService.saveAccountSnapshot] with a cash balance of 0 by default,
  /// since most of these tests only care about the positions.
  Future<void> saveSnapshot({
    required String accountId,
    required DateTime date,
    required List<({String securityId, double quantity, double avgCostPrice})>
    positions,
    double cash = 0,
    String? replaceSnapshotId,
  }) {
    return service.saveAccountSnapshot(
      accountId: accountId,
      date: date,
      positions: positions,
      cash: cash,
      replaceSnapshotId: replaceSnapshotId,
    );
  }

  Future<void> insertPricePoint(String security, double price, DateTime date) {
    return db
        .into(db.securityPrices)
        .insert(
          SecurityPriceInDB(
            id: 'sph-${security}_${date.microsecondsSinceEpoch}',
            securityID: security,
            date: date,
            price: price,
          ),
        );
  }

  group('transaction edits and available positions', () {
    late TransactionService transactions;

    setUp(() async {
      transactions = TransactionService.forTesting(db);
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 10);
    });

    TransactionInDB trade(
      String id,
      double units,
      int day, {
      String security = securityId,
    }) => TransactionInDB(
      id: id,
      type: TransactionType.investment,
      accountID: accountId,
      securityID: security,
      quantity: units,
      pricePerUnit: 10,
      value: -units * 10,
      date: DateTime(2026, 1, day),
      isHidden: false,
    );

    Future<void> checkUnits(double expected) async {
      final live = await service.getHolding(accountId, securityId).first;
      final cached = await (db.select(
        db.holdings,
      )..where((h) => h.securityID.equals(securityId))).getSingleOrNull();
      final market = await service
          .getHoldingsMarketValue(accountIds: [accountId])
          .first;
      expect(live?.quantity ?? 0, closeTo(expected, 1e-16));
      expect(cached?.quantity ?? 0, closeTo(expected, 1e-16));
      expect(market, closeTo(expected * 10, 1e-14));
    }

    for (final (initial, sold, remainder) in [
      (1.0, 0.99999, 0.00001),
      (1000.0, 999.999, 0.001),
    ]) {
      for (final largeFirst in [true, false]) {
        test(
          'equal-time sales close $initial units (large first: $largeFirst)',
          () async {
            await transactions.insertTransaction(trade('buy', initial, 1));
            await transactions.insertTransaction(
              trade(largeFirst ? 'a' : 'z', -sold, 2),
            );
            final limit = await service.saleLimit(
              accountId: accountId,
              securityId: securityId,
              date: DateTime(2026, 1, 2),
            );
            expect(limit.allows(remainder), isTrue);
            expect(limit.allows(remainder + 1e-8), isFalse);
            await transactions.insertTransaction(
              trade(largeFirst ? 'z' : 'a', -remainder, 2),
            );
            await checkUnits(0);

            // A closed position cannot lend its rounding allowance to another sale.
            await expectLater(
              transactions.insertTransaction(trade('extra', -1e-15, 3)),
              throwsA(isA<InsufficientUnitsException>()),
            );
            await transactions.insertTransaction(trade('tiny', 1e-15, 4));
            await checkUnits(1e-15);
            await expectLater(
              transactions.insertTransaction(trade('too-many', -2e-15, 5)),
              throwsA(isA<InsufficientUnitsException>()),
            );
          },
        );
      }

      test('a direct sale can close the last $remainder units', () async {
        await transactions.insertTransaction(trade('buy', initial, 1));
        await transactions.insertTransaction(trade('sold', -sold, 2));
        await service.sell(
          accountId: accountId,
          securityId: securityId,
          quantity: remainder,
          pricePerUnit: 10,
          date: DateTime(2026, 1, 3),
        );
        expect(await db.select(db.transactions).get(), hasLength(3));
        await checkUnits(0);
      });
    }

    test(
      'a snapshot does not fund uncovered sales in single or batch edits',
      () async {
        const broker = 'snapshot';
        await insertAccount(broker, AccountTrackingMode.holdings);
        await saveSnapshot(
          accountId: broker,
          date: DateTime(2026, 1, 1),
          positions: [(securityId: securityId, quantity: 7, avgCostPrice: 10)],
          cash: 100,
        );
        final sale = trade('sale', -2, 3).copyWith(
          accountID: broker,
          status: const Value(TransactionStatus.voided),
        );
        final buy = trade('buy', 1, 2);
        await transactions.insertTransaction(sale);
        await transactions.insertTransaction(buy);

        await expectLater(
          transactions.updateStatus(sale.id, TransactionStatus.reconciled),
          throwsA(isA<SnapshotTradePostingException>()),
        );
        await expectLater(
          transactions.updateTransactions([
            trade('buy', 3, 2),
            sale.copyWith(status: const Value(TransactionStatus.reconciled)),
          ]),
          throwsA(isA<SnapshotTradePostingException>()),
        );
        expect(
          await db.select(db.transactions).get(),
          unorderedEquals([buy, sale]),
        );
        expect(
          (await service.getHolding(accountId, securityId).first)!.quantity,
          1,
        );
        expect(
          (await service.getHolding(broker, securityId).first)!.quantity,
          7,
        );
        expect(
          (await service.getAccountSnapshots(broker).first).single.cash,
          100,
        );
      },
    );

    test('a snapshot account rejects direct trades even with enough earlier purchases', () async {
      const broker = 'snapshot-direct';
      await insertAccount(broker, AccountTrackingMode.holdings);
      await insertTrade(
        account: broker,
        quantity: 5,
        price: 10,
        date: DateTime(2026, 1, 1),
      );
      await saveSnapshot(
        accountId: broker,
        date: DateTime(2026, 1, 2),
        positions: [(securityId: securityId, quantity: 5, avgCostPrice: 10)],
        cash: 50,
      );
      final before = await db.select(db.transactions).getSingle();
      final mirror = await db.select(db.holdings).getSingle();
      final blocked = throwsA(
        isA<SnapshotTradePostingException>().having(
          (error) => transactionWriteError(t, error).title,
          'message',
          t.transaction.list.snapshot_trade,
        ),
      );

      await expectLater(
        service.buy(
          accountId: broker,
          securityId: securityId,
          quantity: 1,
          pricePerUnit: 10,
        ),
        blocked,
      );
      await expectLater(
        service.sell(
          accountId: broker,
          securityId: securityId,
          quantity: 1,
          pricePerUnit: 10,
        ),
        blocked,
      );
      for (final units in [1.0, -1.0]) {
        final row = trade('new', units, 3).copyWith(accountID: broker);
        await expectLater(transactions.insertTransaction(row), blocked);
        await expectLater(
          transactions.saveTransactionWithDetails(
            row,
            isEdit: false,
            tagIds: [],
          ),
          blocked,
        );
      }
      expect(await db.select(db.transactions).getSingle(), before);
      expect(await db.select(db.holdings).getSingle(), mirror);

      await expectLater(
        transactions.updateTransaction(
          before.copyWith(date: DateTime(2026, 1, 3)),
        ),
        blocked,
      );
      await transactions.updateTransaction(
        before.copyWith(date: DateTime(2026, 1, 1, 1)),
      );
      await transactions.updateTransaction(
        before.copyWith(notes: const Value('Historic buy')),
      );
      expect(
        (await db.select(db.transactions).getSingle()).notes,
        'Historic buy',
      );
      expect(await db.select(db.holdings).getSingle(), mirror);
    });

    for (final units in [1.0, -1.0]) {
      test(
        'a posted $units trade must stay on the same side of the effective snapshot',
        () async {
          const broker = 'snapshot-boundary';
          await insertAccount(broker, AccountTrackingMode.holdings);
          final boundary = DateTime(2026, 1, 4);
          final later = boundary.add(const Duration(milliseconds: 1));
          await insertTrade(
            account: broker,
            quantity: 5,
            price: 10,
            date: DateTime(2026),
          );
          final before = trade('before', units, 3).copyWith(accountID: broker);
          final after = trade('after', units, 5).copyWith(accountID: broker);
          await db.into(db.transactions).insert(before);
          await db.into(db.transactions).insert(after);
          await saveSnapshot(
            accountId: broker,
            date: DateTime(2026, 1, 2),
            positions: [],
          );
          await saveSnapshot(
            accountId: broker,
            date: boundary,
            positions: [
              (securityId: securityId, quantity: 4, avgCostPrice: 10),
            ],
            cash: 60,
          );
          final mirror = await db.select(db.holdings).getSingle();

          final atBoundary = before.copyWith(date: boundary);
          await transactions.updateTransaction(atBoundary);
          await expectLater(
            transactions.updateTransaction(atBoundary.copyWith(date: later)),
            throwsA(isA<SnapshotTradePostingException>()),
          );
          await expectLater(
            transactions.updateTransactions([
              atBoundary.copyWith(notes: const Value('must roll back')),
              after.copyWith(date: boundary),
            ]),
            throwsA(isA<SnapshotTradePostingException>()),
          );
          final rows = await db.select(db.transactions).get();
          expect(rows, containsAll([atBoundary, after]));
          expect(await db.select(db.holdings).getSingle(), mirror);
        },
      );

      for (final status in [
        TransactionStatus.pending,
        TransactionStatus.voided,
      ]) {
        test(
          'snapshot mode rejects posting $units units from $status and rolls back the batch',
          () async {
            const broker = 'snapshot-post';
            await insertAccount(broker, AccountTrackingMode.holdings);
            await insertTrade(
              account: broker,
              quantity: 2,
              price: 10,
              date: DateTime(2026),
            );
            await saveSnapshot(
              accountId: broker,
              date: DateTime(2026, 1, 2),
              positions: [
                (securityId: securityId, quantity: 2, avgCostPrice: 10),
              ],
              cash: 80,
            );
            final scheduled = trade(
              'scheduled',
              units,
              3,
            ).copyWith(accountID: broker, status: Value(status));
            await db.into(db.transactions).insert(scheduled);
            final other = trade('other', 1, 1);
            await transactions.insertTransaction(other);
            final rows = await db.select(db.transactions).get();
            final mirrors = await db.select(db.holdings).get();

            final blocked = throwsA(isA<SnapshotTradePostingException>());
            await expectLater(
              transactions.updateStatus(scheduled.id, null),
              blocked,
            );
            await expectLater(
              transactions.updateTransactions([
                trade('other', 4, 1),
                scheduled.copyWith(
                  status: const Value(TransactionStatus.reconciled),
                ),
              ]),
              blocked,
            );
            expect(
              await db.select(db.transactions).get(),
              unorderedEquals(rows),
            );
            expect(
              await db.select(db.holdings).get(),
              unorderedEquals(mirrors),
            );
          },
        );
      }
    }

    test('old deficits can shrink in snapshot mode without changing the mirrored position', () async {
      const broker = 'repair';
      await insertAccount(broker, AccountTrackingMode.holdings);
      await saveSnapshot(
        accountId: broker,
        date: DateTime(2026, 1, 1),
        positions: [(securityId: securityId, quantity: 7, avgCostPrice: 10)],
      );
      await insertTrade(
        account: broker,
        quantity: 1,
        price: 10,
        date: DateTime(2026, 1, 2),
      );
      final sale = trade('legacy', -3, 3).copyWith(accountID: broker);
      await db.into(db.transactions).insert(sale);
      final reduced = sale.copyWith(quantity: const Value(-2), value: 20);
      await transactions.updateTransaction(reduced);
      await expectLater(
        transactions.updateTransactions([sale]),
        throwsA(isA<InsufficientUnitsException>()),
      );
      expect(await db.select(db.transactions).get(), contains(reduced));
      expect((await service.getHolding(broker, securityId).first)!.quantity, 7);
    });

    for (final saleFirst in [true, false]) {
      test(
        'buys precede sales at equal instants regardless of IDs (sale first: $saleFirst)',
        () async {
          final buy = trade(saleFirst ? 'z' : 'a', 2, 1);
          final sale = trade(saleFirst ? 'a' : 'z', -2, 2);
          await transactions.insertTransaction(buy);
          await transactions.insertTransaction(sale);
          await transactions.updateTransaction(sale.copyWith(date: buy.date));
          await checkUnits(0);
          expect(
            await service.availableUnitsForSale(
              accountId: accountId,
              securityId: securityId,
              date: buy.date,
            ),
            0,
          );
        },
      );

      test(
        'bulk restore validates the final history (sale selected first: $saleFirst)',
        () async {
          final buy = trade('buy', 2, 1);
          final sale = trade('sale', -2, 2);
          await transactions.insertTransaction(buy);
          await transactions.insertTransaction(sale);
          final selection = saleFirst ? [sale, buy] : [buy, sale];
          for (final status in [
            TransactionStatus.voided,
            TransactionStatus.reconciled,
          ]) {
            await transactions.updateTransactions(
              selection.map((t) => t.copyWith(status: Value(status))),
            );
            final stored = await db.select(db.transactions).get();
            expect(stored.map((t) => t.status), everyElement(status));
            await checkUnits(0);
          }
          await transactions.deleteTransactions(selection.map((t) => t.id));
          expect(await db.select(db.transactions).get(), isEmpty);
        },
      );
    }

    test('an earlier purchase cannot be reduced, moved, cancelled or removed past a covered sale', () async {
      final buy = trade('buy', 2, 1);
      final sale = trade('sale', -2, 2);
      final later = trade('later', 3, 3);
      for (final row in [buy, sale, later]) {
        await transactions.insertTransaction(row);
      }

      for (final edit in [
        () => transactions.updateTransaction(trade('buy', 1, 1)),
        () => transactions.updateTransaction(trade('buy', 2, 4)),
        () => transactions.updateStatus(buy.id, TransactionStatus.voided),
        () => transactions.updateStatus(buy.id, TransactionStatus.pending),
        () => transactions.deleteTransaction(buy.id),
      ]) {
        await expectLater(edit(), throwsA(isA<InsufficientUnitsException>()));
        expect(
          await db.select(db.transactions).get(),
          unorderedEquals([buy, sale, later]),
        );
        await checkUnits(3);
      }
    });

    test(
      'one invalid position rolls back all rows and holding updates in a batch',
      () async {
        await insertSecurity('other', currentPrice: 10);
        final first = trade('first', 1, 1, security: 'other');
        final buy = trade('buy', 2, 1);
        final sale = trade('sale', -2, 2);
        for (final row in [first, buy, sale]) {
          await transactions.insertTransaction(row);
        }
        await expectLater(
          transactions.updateTransactions([
            trade('first', 3, 1, security: 'other'),
            trade('buy', 1, 1),
          ]),
          throwsA(isA<InsufficientUnitsException>()),
        );
        expect(
          await db.select(db.transactions).get(),
          unorderedEquals([first, buy, sale]),
        );
        expect((await db.select(db.holdings).getSingle()).quantity, 1);
      },
    );

    test('a restored shortfall can be repaired in stages without allowing new deficits', () async {
      final old = trade('old', -3, 3);
      await db.into(db.transactions).insert(old);
      await transactions.insertTransaction(trade('repair', 1, 1));
      await expectLater(
        transactions.updateTransaction(trade('old', -4, 3)),
        throwsA(isA<InsufficientUnitsException>()),
      );
      await expectLater(
        transactions.insertTransaction(trade('extra', -1, 4)),
        throwsA(isA<InsufficientUnitsException>()),
      );
      await transactions.insertTransaction(trade('rest', 2, 2));
      await checkUnits(0);
      expect((await db.select(db.transactions).get()), contains(old));
    });

    test('a restored posted sale stays funded without entering the current holding early', () async {
      final buy = trade('buy', 2, 1);
      await transactions.insertTransaction(buy);
      final later = trade('future', -2, 2).copyWith(
        date: DateTime.now().add(const Duration(days: 1)),
        status: const Value(TransactionStatus.reconciled),
      );
      await db.into(db.transactions).insert(later);
      await expectLater(
        transactions.updateStatus(buy.id, TransactionStatus.voided),
        throwsA(isA<InsufficientUnitsException>()),
      );
      expect(
        await db.select(db.transactions).get(),
        unorderedEquals([buy, later]),
      );
      await checkUnits(2);
    });

    test('positive fractions accumulate and a zero position cannot fund even a tiny sale', () async {
      const step = 0.0000001;
      await transactions.insertTransaction(trade('one', step, 1));
      await checkUnits(step);
      await transactions.insertTransaction(trade('two', step, 2));
      await checkUnits(2 * step);
      expect(
        await service.availableUnitsForSale(
          accountId: accountId,
          securityId: securityId,
          date: DateTime(2026, 1, 3),
        ),
        closeTo(2 * step, 1e-16),
      );
      await transactions.insertTransaction(trade('all', -2 * step, 3));
      await checkUnits(0);
      expect(HoldingService.canSell(1e-12, 0), isFalse);
      await expectLater(
        transactions.insertTransaction(trade('extra', -1e-12, 4)),
        throwsA(isA<InsufficientUnitsException>()),
      );
      await service.sell(
        accountId: accountId,
        securityId: securityId,
        quantity: step,
        pricePerUnit: 10,
      );
      expect(await db.select(db.transactions).get(), hasLength(3));
    });

    test(
      'a future trade stays pending until accepted today or confirmed when due',
      () async {
        await db
            .into(db.currencies)
            .insert(
              const CurrencyInDB(
                code: 'USD',
                symbol: r'$',
                name: 'US Dollar',
                decimalPlaces: 2,
                isDefault: true,
                type: 0,
              ),
            );
        final now = DateTime.now();
        await insertTrade(
          quantity: 2,
          price: 10,
          date: now.add(const Duration(days: 2)),
          status: TransactionStatus.pending,
        );
        final pending = await db.select(db.transactions).getSingle();
        final due = pending.copyWith(
          id: 'due',
          date: now.subtract(const Duration(days: 1)),
        );
        await transactions.insertTransaction(due);

        await expectLater(
          transactions.updateTransactions([
            for (final trade in [due, pending])
              trade.copyWith(status: const Value(TransactionStatus.reconciled)),
          ]),
          throwsA(isA<FutureTradeException>()),
        );
        await expectLater(
          transactions.updateStatus(pending.id, null),
          throwsA(isA<FutureTradeException>()),
        );
        final selection = await db.select(db.transactions).get();
        expect(
          selection.map((t) => t.status),
          everyElement(TransactionStatus.pending),
        );
        expect(await service.getHoldingsForAccount(accountId).first, isEmpty);

        final saved = (await transactions
            .getTransactionById(pending.id)
            .first)!;
        await transactions.updateTransaction(
          buildAcceptedTransaction(saved, datetime: now),
        );
        expect(
          (await service.getHolding(accountId, securityId).first)!.quantity,
          2,
        );
        expect(
          (await transactions.getTransactionById(pending.id).first)!.date,
          now,
        );
        await transactions.updateStatus(due.id, TransactionStatus.reconciled);
        expect(
          (await service.getHolding(accountId, securityId).first)!.quantity,
          4,
        );
      },
    );

    test(
      'moving a posted buy into the future leaves its position and date intact',
      () async {
        final now = DateTime.now();
        await service.buy(
          accountId: accountId,
          securityId: securityId,
          quantity: 2,
          pricePerUnit: 10,
          date: now,
        );
        final trade = await db.select(db.transactions).getSingle();
        final later = now.add(const Duration(days: 1));
        await expectLater(
          transactions.updateTransactions([trade.copyWith(date: later)]),
          throwsA(isA<FutureTradeException>()),
        );
        expect((await db.select(db.transactions).getSingle()).date, trade.date);
        await expectLater(
          service.buy(
            accountId: accountId,
            securityId: securityId,
            quantity: 1,
            pricePerUnit: 10,
            date: later,
          ),
          throwsA(isA<FutureTradeException>()),
        );
        expect(
          (await service.getHolding(accountId, securityId).first)!.quantity,
          2,
        );
      },
    );

    test(
      'restored future buys are unavailable on every current position view',
      () async {
        await db
            .into(db.currencies)
            .insert(Currency(code: 'USD', name: 'Dollar', symbol: r'$'));
        final now = DateTime.now();
        await insertTrade(
          quantity: 2,
          price: 10,
          date: now.subtract(const Duration(hours: 1)),
        );
        await insertTrade(
          quantity: 2,
          price: 30,
          date: now.add(const Duration(days: 2)),
          status: TransactionStatus.reconciled,
        );
        await insertHolding(accountId, securityId, quantity: 4, avgCost: 20);
        final trades = await db.select(db.transactions).get();
        final position = (await service
            .getHolding(accountId, securityId)
            .first)!;
        expect((position.quantity, position.avgCostPrice), (2, 10));
        expect(
          (await service.getHoldingsForAccount(accountId).first)
              .single
              .quantity,
          2,
        );
        expect((await service.getAllHoldings().first).single.quantity, 2);
        expect(
          (await service.getHoldingsForSecurity(securityId).first)
              .single
              .data
              .quantity,
          2,
        );

        await service.sell(
          accountId: accountId,
          securityId: securityId,
          quantity: 3,
          pricePerUnit: 10,
        );
        await service.recomputeHolding(
          accountId: accountId,
          securityId: securityId,
        );
        final cache = await db.select(db.holdings).getSingle();
        expect((cache.quantity, cache.avgCostPrice), (2, 10));
        expect(await db.select(db.transactions).get(), unorderedEquals(trades));
      },
    );

    test(
      'a live position appears when a restored buy falls due without a write',
      () async {
        var now = DateTime(2026, 1, 3);
        final due = now.add(const Duration(milliseconds: 150));
        final live = HoldingService.forTesting(db, clock: () => now);
        await insertTrade(
          quantity: 2,
          price: 12,
          date: due,
          status: TransactionStatus.reconciled,
        );
        await live.recomputeHolding(
          accountId: accountId,
          securityId: securityId,
        );
        final positions = StreamIterator(
          live.getHolding(accountId, securityId),
        );
        final values = StreamIterator(
          live.getHoldingsMarketValue(accountIds: [accountId]),
        );
        addTearDown(positions.cancel);
        addTearDown(values.cancel);
        expect(await positions.moveNext(), isTrue);
        expect(positions.current, isNull);
        expect(await values.moveNext(), isTrue);
        expect(values.current, 0);

        now = due;
        expect(
          await positions.moveNext().timeout(const Duration(seconds: 5)),
          isTrue,
        );
        expect(positions.current!.quantity, 2);
        expect(
          await values.moveNext().timeout(const Duration(seconds: 5)),
          isTrue,
        );
        expect(values.current, 20);
        expect(
          (await live.getHoldingsForAccount(accountId).first).single.quantity,
          2,
        );
        expect(
          (await db.select(db.transactions).getSingle()).status,
          TransactionStatus.reconciled,
        );
      },
    );

    test(
      'the write rechecks available units without counting the edited sale',
      () async {
        final now = DateTime.now();
        await insertTrade(
          quantity: 5,
          price: 10,
          date: now.subtract(const Duration(days: 3)),
        );
        await insertTrade(
          quantity: -2,
          price: 10,
          date: now.subtract(const Duration(days: 1)),
        );
        final sale = (await db.select(db.transactions).get()).singleWhere(
          (trade) => trade.quantity! < 0,
        );
        expect(
          await service.availableUnitsForSale(
            accountId: accountId,
            securityId: securityId,
            date: sale.date,
            editingId: sale.id,
          ),
          5,
        );

        // Another sale posts while the first sale is open for editing.
        await insertTrade(
          quantity: -1,
          price: 10,
          date: now.subtract(const Duration(hours: 1)),
        );
        await expectLater(
          transactions.updateTransaction(
            sale.copyWith(quantity: const Value(-5), value: 50),
          ),
          throwsA(isA<InsufficientUnitsException>()),
        );
        final saved = (await db.select(db.transactions).get()).singleWhere(
          (t) => t.id == sale.id,
        );
        expect(saved, sale);
        await transactions.updateTransaction(
          sale.copyWith(quantity: const Value(-4), value: 40),
        );
        expect(await service.getHolding(accountId, securityId).first, isNull);
      },
    );

    test('bulk void and single status changes rebuild the position', () async {
      for (final day in [1, 2]) {
        await service.buy(
          accountId: accountId,
          securityId: securityId,
          quantity: 2,
          pricePerUnit: 10,
          date: DateTime(2026, 1, day),
        );
      }
      final trades = await db.select(db.transactions).get();
      expect(
        (await service.getHolding(accountId, securityId).first)!.quantity,
        4,
      );
      await transactions.updateTransactions(
        trades.map(
          (row) => row.copyWith(status: const Value(TransactionStatus.voided)),
        ),
      );
      expect(await service.getHoldingsForAccount(accountId).first, isEmpty);

      await transactions.updateStatus(
        trades.first.id,
        TransactionStatus.reconciled,
      );
      expect(
        (await service.getHolding(accountId, securityId).first)!.quantity,
        2,
      );
      await transactions.updateStatus(
        trades.first.id,
        TransactionStatus.pending,
      );
      expect(await service.getHoldingsForAccount(accountId).first, isEmpty);
    });

    test(
      'moving a buy past a sale replays the cost basis in date order',
      () async {
        await insertTrade(quantity: 2, price: 10, date: DateTime(2026, 1, 1));
        await insertTrade(quantity: 2, price: 30, date: DateTime(2026, 1, 2));
        await insertTrade(quantity: -2, price: 20, date: DateTime(2026, 1, 3));
        await service.recomputeHolding(
          accountId: accountId,
          securityId: securityId,
        );
        final trades = await db.select(db.transactions).get();
        final buy = trades.singleWhere((t) => t.pricePerUnit == 30);
        await transactions.updateTransactions([
          buy.copyWith(date: DateTime(2026, 1, 4)),
        ]);
        final holding = (await service
            .getHolding(accountId, securityId)
            .first)!;
        expect((holding.quantity, holding.avgCostPrice), (2, 30));
      },
    );

    test('a failed position update rolls back the status change', () async {
      await service.buy(
        accountId: accountId,
        securityId: securityId,
        quantity: 2,
        pricePerUnit: 10,
        date: DateTime(2026, 1, 1),
      );
      final trade = await db.select(db.transactions).getSingle();
      await db.customStatement("""
        CREATE TRIGGER reject_delete BEFORE DELETE ON holdings
        BEGIN SELECT RAISE(ABORT, 'replay failed'); END
      """);
      await expectLater(
        transactions.updateTransactions([
          trade.copyWith(status: const Value(TransactionStatus.voided)),
        ]),
        throwsA(isA<SqliteException>()),
      );
      expect(
        (await db.select(db.transactions).getSingle()).status,
        trade.status,
      );
      expect(
        (await service.getHolding(accountId, securityId).first)!.quantity,
        2,
      );
    });

    test('editing an old trade preserves snapshot-backed positions', () async {
      const broker = 'snapshot-broker';
      await insertAccount(broker, AccountTrackingMode.holdings);
      await insertTrade(
        account: broker,
        quantity: 2,
        price: 10,
        date: DateTime(2026),
      );
      await saveSnapshot(
        accountId: broker,
        date: DateTime(2026, 2),
        positions: [(securityId: securityId, quantity: 7, avgCostPrice: 10)],
      );
      final trade = await db.select(db.transactions).getSingle();
      await transactions.updateTransactions([
        trade.copyWith(status: const Value(TransactionStatus.voided)),
      ]);
      await expectLater(
        transactions.updateStatus(trade.id, null),
        throwsA(isA<SnapshotTradePostingException>()),
      );
      expect(
        (await db.select(db.transactions).getSingle()).status,
        TransactionStatus.voided,
      );
      expect((await service.getHolding(broker, securityId).first)!.quantity, 7);
    });
  });

  test('computes weighted-average cost across several buys', () async {
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
    await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 2, 1));

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding, isNotNull);
    expect(holding!.quantity, 20);
    expect(holding.avgCostPrice, 150);
  });

  test('keeps the average cost after a partial sell', () async {
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
    await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 2, 1));
    await insertTrade(quantity: -5, price: 300, date: DateTime(2026, 3, 1));

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding, isNotNull);
    expect(holding!.quantity, 15);
    // Selling does not change the weighted-average cost basis.
    expect(holding.avgCostPrice, 150);
  });

  test('deletes the holding when the position is fully sold', () async {
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
    await insertTrade(quantity: -10, price: 120, date: DateTime(2026, 2, 1));

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding, isNull);
  });

  test('replays trades in date order regardless of insertion order', () async {
    // Inserted newest-first, but the buy at 200 happens *after* the buy at 100.
    await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 2, 1));
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding!.avgCostPrice, 150);
  });

  test('ignores trades from other accounts or securities', () async {
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
    await insertTrade(
      quantity: 5,
      price: 50,
      date: DateTime(2026, 1, 2),
      account: 'acc-2',
    );
    await insertTrade(
      quantity: 7,
      price: 70,
      date: DateTime(2026, 1, 3),
      security: 'sec-2',
    );

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding!.quantity, 10);
    expect(holding.avgCostPrice, 100);
  });

  test('ignores recurrent rules and pending or voided trades', () async {
    await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
    await insertTrade(
      quantity: 5,
      price: 50,
      date: DateTime(2026, 1, 2),
      intervalPeriod: Periodicity.month,
    );
    await insertTrade(
      quantity: 6,
      price: 60,
      date: DateTime(2026, 1, 3),
      status: TransactionStatus.pending,
    );
    await insertTrade(
      quantity: 7,
      price: 70,
      date: DateTime(2026, 1, 4),
      status: TransactionStatus.voided,
    );

    await service.recomputeHolding(
      accountId: accountId,
      securityId: securityId,
    );

    final holding = await service.getHolding(accountId, securityId).first;
    expect(holding!.quantity, 10);
    expect(holding.avgCostPrice, 100);
  });

  group('time-aware market value', () {
    test(
      'transactions mode uses quantity and price as of the given date',
      () async {
        await insertAccount(accountId, AccountTrackingMode.transactions);
        await insertSecurity(securityId, currentPrice: 300);
        await insertHolding(accountId, securityId, quantity: 20, avgCost: 150);

        await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
        await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 2, 1));

        await insertPricePoint(securityId, 100, DateTime(2026, 1, 1));
        await insertPricePoint(securityId, 200, DateTime(2026, 2, 1));
        await insertPricePoint(securityId, 300, DateTime(2026, 3, 1));

        final janValue = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 1, 15),
            )
            .first;
        // Only the January buy has happened, at the January price.
        expect(janValue, closeTo(10 * 100, 0.001));

        final febValue = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 2, 15),
            )
            .first;
        expect(febValue, closeTo(20 * 200, 0.001));

        final marValue = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 3, 15),
            )
            .first;
        expect(marValue, closeTo(20 * 300, 0.001));
      },
    );

    test(
      'transactions mode ignores recurrent rules and pending trades',
      () async {
        await insertAccount(accountId, AccountTrackingMode.transactions);
        await insertSecurity(securityId, currentPrice: 100);

        await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
        await insertTrade(
          quantity: 5,
          price: 100,
          date: DateTime(2026, 1, 2),
          intervalPeriod: Periodicity.month,
        );
        await insertTrade(
          quantity: 6,
          price: 100,
          date: DateTime(2026, 1, 3),
          status: TransactionStatus.pending,
        );

        final value = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 1, 15),
            )
            .first;
        expect(value, closeTo(10 * 100, 0.001));
      },
    );

    test('holdings mode uses the latest snapshot as of the date', () async {
      await insertAccount('acc-h', AccountTrackingMode.holdings);
      await insertSecurity('sec-h', currentPrice: 50);

      await saveSnapshot(
        accountId: 'acc-h',
        date: DateTime(2026, 1, 1),
        positions: [(securityId: 'sec-h', quantity: 2, avgCostPrice: 40)],
      );
      await saveSnapshot(
        accountId: 'acc-h',
        date: DateTime(2026, 2, 1),
        positions: [(securityId: 'sec-h', quantity: 5, avgCostPrice: 42)],
      );

      await insertPricePoint('sec-h', 40, DateTime(2026, 1, 1));
      await insertPricePoint('sec-h', 50, DateTime(2026, 2, 1));

      final janValue = await service
          .getHoldingsMarketValue(
            accountIds: ['acc-h'],
            date: DateTime(2026, 1, 15),
          )
          .first;
      expect(janValue, closeTo(2 * 40, 0.001));

      final febValue = await service
          .getHoldingsMarketValue(
            accountIds: ['acc-h'],
            date: DateTime(2026, 2, 15),
          )
          .first;
      expect(febValue, closeTo(5 * 50, 0.001));
    });

    test(
      'transactions mode reflects a sold-out position at a past date',
      () async {
        await insertAccount(accountId, AccountTrackingMode.transactions);
        await insertSecurity(securityId, currentPrice: 0);

        await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
        await insertTrade(
          quantity: -10,
          price: 120,
          date: DateTime(2026, 2, 1),
        );

        // The position is fully sold, so there is no current holding row.
        await service.recomputeHolding(
          accountId: accountId,
          securityId: securityId,
        );
        expect(await service.getHolding(accountId, securityId).first, isNull);

        await insertPricePoint(securityId, 100, DateTime(2026, 1, 1));
        await insertPricePoint(securityId, 120, DateTime(2026, 2, 1));

        // Even without a current holding, the value at a date when it was
        // still held is derived from the trade history (universe fix).
        final janValue = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 1, 15),
            )
            .first;
        expect(janValue, closeTo(10 * 100, 0.001));

        // After the sale it is worth nothing.
        final marValue = await service
            .getHoldingsMarketValue(
              accountIds: [accountId],
              date: DateTime(2026, 3, 1),
            )
            .first;
        expect(marValue, closeTo(0, 0.001));
      },
    );
  });

  group('trading', () {
    setUp(() async {
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 100);
    });

    test(
      'backdated buys and sells keep the cache aligned with the ledger',
      () async {
        Future<void> buy(int day, double price) => service.buy(
          accountId: accountId,
          securityId: securityId,
          quantity: 2,
          pricePerUnit: price,
          date: DateTime(2026, 1, day),
        );
        Future<void> sell(int day) => service.sell(
          accountId: accountId,
          securityId: securityId,
          quantity: 2,
          pricePerUnit: 15,
          date: DateTime(2026, 1, day),
        );
        Future<void> verify(double quantity, double average) async {
          final cached = await db.select(db.holdings).getSingle();
          final position = (await service
              .getHolding(accountId, securityId)
              .first)!;
          expect((cached.quantity, cached.avgCostPrice), (quantity, average));
          expect(
            (position.quantity, position.avgCostPrice),
            (quantity, average),
          );
        }

        await buy(2, 10);
        await buy(5, 30);
        await sell(1);
        expect(await db.select(db.transactions).get(), hasLength(2));
        await sell(4);
        await verify(2, 30);
        await buy(3, 10);
        await verify(4, 20);
      },
    );

    test('sell refuses to trade more units than are held', () async {
      await service.buy(
        accountId: accountId,
        securityId: securityId,
        quantity: 10,
        pricePerUnit: 100,
      );

      await service.sell(
        accountId: accountId,
        securityId: securityId,
        quantity: 15,
        pricePerUnit: 120,
      );

      final holding = await service.getHolding(accountId, securityId).first;
      expect(holding!.quantity, 10, reason: 'the position is left untouched');

      // The oversized trade must not reach the ledger either, or the cash
      // balance and the position would drift apart.
      final trades = await db.select(db.transactions).get();
      expect(trades.length, 1);
      expect(trades.single.quantity, 10);
    });

    test('a buy writes the position and its cash leg together', () async {
      await service.buy(
        accountId: accountId,
        securityId: securityId,
        quantity: 4,
        pricePerUnit: 25,
        date: DateTime(2026, 1, 1),
      );

      final holding = await service.getHolding(accountId, securityId).first;
      expect(holding!.quantity, 4);

      final trade = (await db.select(db.transactions).get()).single;
      expect(trade.value, -100);
      expect(trade.quantity, 4);
    });
  });

  group('switching tracking mode', () {
    for (final previousSnapshot in [false, true]) {
      test(
        'an empty round trip preserves the original future buy (prior snapshot: $previousSnapshot)',
        () async {
          await insertAccount(accountId, AccountTrackingMode.transactions);
          await insertSecurity(securityId, currentPrice: 10);
          final now = DateTime.now();
          if (previousSnapshot) {
            await saveSnapshot(
              accountId: accountId,
              date: now.subtract(const Duration(days: 3)),
              positions: [
                (securityId: securityId, quantity: 2, avgCostPrice: 10),
              ],
              cash: 80,
            );
          } else {
            await insertHolding(
              accountId,
              securityId,
              quantity: 2,
              avgCost: 10,
            );
          }
          await insertTrade(
            date: now.add(const Duration(days: 2)),
            quantity: 2,
            price: 10,
            status: TransactionStatus.reconciled,
          );
          final original = await db.select(db.transactions).getSingle();

          Future<void> switchTo(AccountTrackingMode mode) async {
            final account = await db.select(db.accounts).getSingle();
            await db.transaction(() async {
              await service.convertTrackingMode(
                accountId: accountId,
                to: mode,
                date: now,
                snapshotCash: 100,
              );
              await db
                  .update(db.accounts)
                  .replace(account.copyWith(trackingMode: mode));
            });
          }

          await switchTo(AccountTrackingMode.holdings);
          expect(await service.getHoldingsForAccount(accountId).first, isEmpty);
          expect(await db.select(db.holdings).get(), isEmpty);
          final snapshots = await service.getAccountSnapshots(accountId).first;
          expect(snapshots.first.cash, 100);
          expect(snapshots.first.positions, isEmpty);
          if (previousSnapshot) {
            expect(snapshots.last.positions.single.row.quantity, 2);
            expect(snapshots.last.cash, 80);
          }

          await switchTo(AccountTrackingMode.transactions);
          expect(await db.select(db.transactions).getSingle(), original);
          expect(await service.getHolding(accountId, securityId).first, isNull);
          expect(await service.getHoldingsMarketValue(date: now).first, 0);
          expect(
            await service.getHoldingsMarketValue(date: original.date).first,
            20,
          );
        },
      );
    }

    test('to holdings snapshots the positions built from trades', () async {
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 200);

      await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
      await service.recomputeHolding(
        accountId: accountId,
        securityId: securityId,
      );

      await service.convertTrackingMode(
        accountId: accountId,
        to: AccountTrackingMode.holdings,
        date: DateTime(2026, 6, 1),
        // The account's cash goes into the snapshot too, or the switch would
        // leave it declaring none and drop that money from the balance.
        snapshotCash: 250,
      );

      final snapshot =
          (await service.getAccountSnapshots(accountId).first).single;
      expect(snapshot.date, DateTime(2026, 6, 1));
      expect(snapshot.cash, 250);
      expect(snapshot.positions.single.row.quantity, 10);
      expect(snapshot.positions.single.row.avgCostPrice, 100);
    });

    test('to transactions anchors the positions with a zero-cash buy', () async {
      await insertAccount('acc-c', AccountTrackingMode.holdings);
      await insertSecurity('sec-c', currentPrice: 60);

      await saveSnapshot(
        accountId: 'acc-c',
        date: DateTime(2026, 1, 1),
        positions: [(securityId: 'sec-c', quantity: 3, avgCostPrice: 50)],
      );

      await service.convertTrackingMode(
        accountId: 'acc-c',
        to: AccountTrackingMode.transactions,
        date: DateTime(2026, 6, 1),
        anchorTradeTitle: 'Opening position',
      );

      // The anchor moves no money: the cash left the account when the position
      // was originally funded, outside of the app's knowledge.
      final trade = (await db.select(db.transactions).get()).single;
      expect(trade.value, 0);
      expect(trade.quantity, 3);
      expect(trade.pricePerUnit, 50);

      // Replaying the trades now reproduces the position, so the account keeps
      // its value in the new mode instead of dropping to zero.
      final holding = await service.getHolding('acc-c', 'sec-c').first;
      expect(holding!.quantity, 3);
      expect(holding.avgCostPrice, 50);

      final value = await service
          .getHoldingsMarketValue(
            accountIds: ['acc-c'],
            date: DateTime(2026, 7, 1),
          )
          .first;
      expect(value, closeTo(3 * 60, 0.001));
    });

    test('to transactions leaves positions that already have trades', () async {
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 100);
      await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
      await insertHolding(accountId, securityId, quantity: 10, avgCost: 100);

      await service.convertTrackingMode(
        accountId: accountId,
        to: AccountTrackingMode.transactions,
      );

      expect((await db.select(db.transactions).get()).length, 1);
    });
  });

  group('hasInvestmentRecords', () {
    setUp(() async {
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 100);
    });

    test('is false for an account without any investment data', () async {
      expect(await service.hasInvestmentRecords(accountId).first, isFalse);
    });

    test('is true with a position', () async {
      await insertHolding(accountId, securityId, quantity: 5, avgCost: 10);

      expect(await service.hasInvestmentRecords(accountId).first, isTrue);
    });

    test('is true with a trade', () async {
      await insertTrade(quantity: 5, price: 10, date: DateTime(2026, 1, 1));

      expect(await service.hasInvestmentRecords(accountId).first, isTrue);
    });

    test('is true with a snapshot, even an empty one', () async {
      await saveSnapshot(
        accountId: accountId,
        date: DateTime(2026, 1, 1),
        positions: [],
        cash: 100,
      );

      expect(await service.hasInvestmentRecords(accountId).first, isTrue);
    });

    test('ignores the records of other accounts', () async {
      await insertAccount('acc-other', AccountTrackingMode.transactions);
      await insertHolding('acc-other', securityId, quantity: 5, avgCost: 10);

      expect(await service.hasInvestmentRecords(accountId).first, isFalse);
    });
  });

  group('summing valuations in the account currency', () {
    HoldingValuationAtDate valuation(
      String currency, {
      required double market,
      required double cost,
    }) => HoldingValuationAtDate(
      accountId: accountId,
      securityId: 'sec-$currency',
      securityName: 'Security $currency',
      securityType: SecurityType.stock,
      currencyId: currency,
      market: market,
      cost: cost,
    );

    test('converts every security currency with its own rate', () {
      final sum = HoldingService.sumValuations(
        [
          valuation('EUR', market: 100, cost: 80),
          valuation('USD', market: 200, cost: 150),
        ],
        (code) => code == 'USD' ? 0.5 : 1,
      );

      expect(sum.market, closeTo(100 + 200 * 0.5, 1e-9));
      expect(sum.cost, closeTo(80 + 150 * 0.5, 1e-9));
      expect(sum.positions, 2);
    });

    test('does not count closed positions', () {
      final sum = HoldingService.sumValuations(
        [
          valuation('EUR', market: 100, cost: 80),
          valuation('EUR', market: 0, cost: 0),
        ],
        (_) => 1,
      );

      expect(sum.positions, 1);
    });

    test('converts each currency with the rate of the requested date', () async {
      Future<void> insertCurrency(String code) => db
          .into(db.currencies)
          .insert(
            CurrencyInDB(
              code: code,
              symbol: code,
              name: code,
              decimalPlaces: 2,
              isDefault: false,
              type: 0,
            ),
          );

      Future<void> insertRate(String code, DateTime date, double rate) => db
          .into(db.exchangeRates)
          .insert(
            ExchangeRateInDB(
              id: 'rate-$code-${date.millisecondsSinceEpoch}',
              date: date,
              currencyCode: code,
              exchangeRate: rate,
            ),
          );

      // EUR is the base currency: the rates are the value of 1 unit in EUR
      await insertCurrency('EUR');
      await insertCurrency('USD');
      await insertCurrency('GBP');
      await insertRate('USD', DateTime(2026, 1, 1), 0.5);
      await insertRate('USD', DateTime(2026, 3, 1), 0.8);
      await insertRate('GBP', DateTime(2026, 1, 1), 1.2);

      final valuations = [
        valuation('USD', market: 100, cost: 80),
        valuation('GBP', market: 50, cost: 40),
        valuation('EUR', market: 10, cost: 10),
      ];

      final february = await service
          .sumValuationsIn(valuations, 'EUR', date: DateTime(2026, 2, 15))
          .first;
      expect(february.market, closeTo(100 * 0.5 + 50 * 1.2 + 10, 1e-9));
      expect(february.cost, closeTo(80 * 0.5 + 40 * 1.2 + 10, 1e-9));
      expect(february.positions, 3);

      // The USD rate changed on March 1st, the GBP one did not
      final march = await service
          .sumValuationsIn(valuations, 'EUR', date: DateTime(2026, 3, 15))
          .first;
      expect(march.market, closeTo(100 * 0.8 + 50 * 1.2 + 10, 1e-9));
      expect(march.cost, closeTo(80 * 0.8 + 40 * 1.2 + 10, 1e-9));
    });

    test('adds up without any rate when everything is in the account currency',
        () async {
      final sum = await service
          .sumValuationsIn([
            valuation('USD', market: 100, cost: 80),
            valuation('USD', market: 50, cost: 60),
          ], 'USD')
          .first;

      expect(sum.market, 150);
      expect(sum.cost, 140);
    });
  });

  group('per-holding valuation at date', () {
    test('transactions mode reports market and cost basis at date', () async {
      await insertAccount(accountId, AccountTrackingMode.transactions);
      await insertSecurity(securityId, currentPrice: 300);
      await insertHolding(accountId, securityId, quantity: 20, avgCost: 150);

      await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
      await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 2, 1));

      await insertPricePoint(securityId, 100, DateTime(2026, 1, 1));
      await insertPricePoint(securityId, 200, DateTime(2026, 2, 1));
      await insertPricePoint(securityId, 300, DateTime(2026, 3, 1));

      final valuations = await service
          .getHoldingValuationsAtDate(DateTime(2026, 3, 15))
          .first;

      expect(valuations.length, 1);
      final v = valuations.single;
      expect(v.securityId, securityId);
      expect(v.securityType, SecurityType.stock);
      expect(v.currencyId, 'USD');
      expect(v.market, closeTo(20 * 300, 0.001));
      // Weighted-average cost = (10*100 + 10*200) / 20 = 150.
      expect(v.cost, closeTo(20 * 150, 0.001));

      // Earlier in time only the January buy counts.
      final janValuations = await service
          .getHoldingValuationsAtDate(DateTime(2026, 1, 15))
          .first;
      expect(janValuations.single.market, closeTo(10 * 100, 0.001));
      expect(janValuations.single.cost, closeTo(10 * 100, 0.001));
    });

    test(
      'cost basis restarts after closing and reopening a position',
      () async {
        await insertAccount(accountId, AccountTrackingMode.transactions);
        await insertSecurity(securityId, currentPrice: 250);

        await insertTrade(quantity: 10, price: 100, date: DateTime(2026, 1, 1));
        await insertTrade(
          quantity: -10,
          price: 150,
          date: DateTime(2026, 2, 1),
        );
        await insertTrade(quantity: 10, price: 200, date: DateTime(2026, 3, 1));

        await insertPricePoint(securityId, 250, DateTime(2026, 3, 1));

        // Averaging every buy ever made would report 150 here. The units held
        // were all bought at 200, so that is the cost basis.
        final valuation =
            (await service
                    .getHoldingValuationsAtDate(DateTime(2026, 4, 1))
                    .first)
                .single;
        expect(valuation.market, closeTo(10 * 250, 0.001));
        expect(valuation.cost, closeTo(10 * 200, 0.001));

        // The SQL path and the replay used to write the holding must agree.
        await service.recomputeHolding(
          accountId: accountId,
          securityId: securityId,
        );
        final holding = await service.getHolding(accountId, securityId).first;
        expect(holding!.avgCostPrice, closeTo(200, 0.001));

        // Between the sale and the re-entry nothing is held.
        final flat =
            (await service
                    .getHoldingValuationsAtDate(DateTime(2026, 2, 15))
                    .first)
                .single;
        expect(flat.market, closeTo(0, 0.001));
        expect(flat.cost, closeTo(0, 0.001));
      },
    );

    test('holdings mode reports market and cost from the snapshot', () async {
      await insertAccount('acc-h3', AccountTrackingMode.holdings);
      await insertSecurity('sec-h3', currentPrice: 50);

      await saveSnapshot(
        accountId: 'acc-h3',
        date: DateTime(2026, 1, 1),
        positions: [(securityId: 'sec-h3', quantity: 2, avgCostPrice: 40)],
      );
      await saveSnapshot(
        accountId: 'acc-h3',
        date: DateTime(2026, 2, 1),
        positions: [(securityId: 'sec-h3', quantity: 5, avgCostPrice: 42)],
      );

      await insertPricePoint('sec-h3', 40, DateTime(2026, 1, 1));
      await insertPricePoint('sec-h3', 50, DateTime(2026, 2, 1));

      final valuations = await service
          .getHoldingValuationsAtDate(DateTime(2026, 2, 15))
          .first;

      final v = valuations.firstWhere((e) => e.securityId == 'sec-h3');
      expect(v.market, closeTo(5 * 50, 0.001));
      expect(v.cost, closeTo(5 * 42, 0.001));
    });
  });

  group('quote refresh', () {
    final first = DateTime(2026, 12, 21, 17, 30);
    final refresh = DateTime(2026, 12, 22, 16, 45);

    setUp(() async {
      await insertAccount(accountId, AccountTrackingMode.holdings);
      for (final symbol in ['AAA', 'BBB.ME']) {
        await db
            .into(db.securities)
            .insert(
              SecurityInDB(
                id: symbol,
                name: symbol,
                type: SecurityType.stock,
                currencyId: 'USD',
                ticker: symbol,
                currentPrice: 100,
              ),
            );
      }
      await saveSnapshot(
        accountId: accountId,
        date: first,
        cash: 120,
        positions: [
          (securityId: 'AAA', quantity: 2, avgCostPrice: 100),
          (securityId: 'BBB.ME', quantity: 5, avgCostPrice: 40),
        ],
      );
    });

    Future<MarketQuote> price(String symbol) async => MarketQuote(
      symbol: symbol,
      currencyCode: 'USD',
      price: symbol == 'AAA' ? 112 : 42,
    );

    for (final withId in [true, false]) {
      test(
        'same-instant save preserves priced snapshots (replace ID: $withId)',
        () async {
          await service.refreshPortfolio(
            accountId,
            fetchQuote: price,
            clock: () => refresh,
          );
          final original =
              (await service.getAccountSnapshots(accountId).first).first;
          const positions = [
            (securityId: 'BBB.ME', quantity: 5.0, avgCostPrice: 40.0),
            (securityId: 'AAA', quantity: 2.0, avgCostPrice: 100.0),
          ];

          await saveSnapshot(
            accountId: accountId,
            date: refresh.toUtc(),
            replaceSnapshotId: withId ? original.id : null,
            cash: 120,
            positions: positions,
          );
          expect(
            (await service.getAccountSnapshots(accountId).first).length,
            2,
          );

          await saveSnapshot(
            accountId: accountId,
            date: refresh,
            replaceSnapshotId: withId ? original.id : null,
            cash: 140,
            positions: positions,
          );
          final snapshots = await service.getAccountSnapshots(accountId).first;
          expect(snapshots.map((s) => s.savedValue), [null, 554, null]);
          expect(snapshots.first.cash, 140);
          expect(snapshots.first.date.isAfter(refresh), isTrue);
          expect(snapshots[1].snapshot, original.snapshot);
          expect(
            snapshots[1].positions.map((p) => p.valuation),
            unorderedEquals(original.positions.map((p) => p.valuation)),
          );
        },
      );
    }

    test('moving a manual snapshot preserves the valued snapshot and other manual entries', () async {
      await service.refreshPortfolio(
        accountId,
        fetchQuote: price,
        clock: () => refresh,
      );
      final before = await service.getAccountSnapshots(accountId).first;
      final manual = before.last;
      await saveSnapshot(
        accountId: accountId,
        date: refresh,
        cash: 130,
        positions: [],
      );
      await saveSnapshot(
        accountId: accountId,
        date: refresh,
        replaceSnapshotId: manual.id,
        cash: 150,
        positions: [],
      );
      final history = await service.getAccountSnapshots(accountId).first;
      expect(history.map((s) => s.cash), [150, 130, 120]);
      expect(history.first.id, manual.id);
      expect(history.last.snapshot, before.first.snapshot);
      expect(history.last.savedValue, 554);
    });

    test(
      'a failed holdings update rolls back the manual edit and both positions',
      () async {
        await service.refreshPortfolio(
          accountId,
          fetchQuote: price,
          clock: () => refresh,
        );
        final date = refresh.add(const Duration(hours: 1));
        await saveSnapshot(
          accountId: accountId,
          date: date,
          cash: 120,
          positions: [
            (securityId: 'AAA', quantity: 2, avgCostPrice: 100),
            (securityId: 'BBB.ME', quantity: 5, avgCostPrice: 40),
          ],
        );
        final history = await service.getAccountSnapshots(accountId).first;
        final holdings = await db.select(db.holdings).get();
        await db.customStatement('''
        CREATE TRIGGER reject_holding BEFORE UPDATE ON holdings
        WHEN NEW.securityID = 'AAA'
        BEGIN SELECT RAISE(ABORT, 'rejected'); END
      ''');

        await expectLater(
          saveSnapshot(
            accountId: accountId,
            date: date,
            replaceSnapshotId: history.first.id,
            cash: 140,
            positions: [
              (securityId: 'BBB.ME', quantity: 4, avgCostPrice: 44),
              (securityId: 'AAA', quantity: 3, avgCostPrice: 90),
            ],
          ),
          throwsA(isA<Exception>()),
        );
        final after = await service.getAccountSnapshots(accountId).first;
        expect(after.map((s) => s.snapshot), history.map((s) => s.snapshot));
        expect(after.map((s) => s.savedValue), [null, 554, null]);
        expect(
          after.first.positions.map((p) => p.row),
          unorderedEquals(history.first.positions.map((p) => p.row)),
        );
        expect(await db.select(db.holdings).get(), unorderedEquals(holdings));
      },
    );

    test('a security used only in history cannot be deleted until its snapshot is removed', () async {
      await db.customStatement('PRAGMA foreign_keys = ON');
      final securities = SecurityService.forTesting(db);
      await service.refreshPortfolio(
        accountId,
        fetchQuote: price,
        clock: () => refresh,
      );
      final history = await service.getAccountSnapshots(accountId).first;
      await service.deleteAccountSnapshot(history.last.id, accountId);
      await saveSnapshot(
        accountId: accountId,
        date: refresh.add(const Duration(hours: 1)),
        positions: [],
      );

      expect(await securities.deleteSecurity('AAA'), 0);
      final saved = (await service.getAccountSnapshots(accountId).first).last;
      expect(saved.savedValue, 554);
      expect(saved.positionsCount, 2);

      await service.deleteAccountSnapshot(saved.id, accountId);
      expect(await securities.deleteSecurity('AAA'), 1);
    });

    test('cash uses the original instant across time zones and excludes the anchor posting', () async {
      await db.customStatement(
        "UPDATE accountSnapshots SET date = '2026-12-21T10:00:00.100 +01:00', cash = 100",
      );
      await db.customStatement('''
        INSERT INTO transactions(id, accountID, date, type, value, categoryID) VALUES
          ('anchor', 'acc-1', '2026-12-21T09:00:00.100Z', 'I', 20, 'income'),
          ('deposit', 'acc-1', '2026-12-21T05:00:00.000 -05:00', 'I', 10, 'income'),
          ('early', 'acc-1', '2026-12-21T17:00:00.000 +09:00', 'I', 99, 'income')
      ''');
      await service.refreshPortfolio(
        accountId,
        fetchQuote: price,
        clock: () => refresh,
      );
      expect(
        (await service.getAccountSnapshots(accountId).first).first.cash,
        110,
      );
    });

    test(
      'historical snapshots retain the conversion used for market prices',
      () async {
        await db
            .into(db.currencies)
            .insert(Currency(code: 'RUB', name: 'Ruble', symbol: '₽'));
        await db
            .into(db.userSettings)
            .insert(
              const UserSetting(
                settingKey: SettingKey.preferredCurrency,
                settingValue: 'USD',
              ),
            );
        await (db.update(db.securities)..where((s) => s.id.equals('BBB.ME')))
            .write(const SecuritiesCompanion(currencyId: Value('RUB')));
        Future<MarketQuote> load(String symbol) async => symbol == 'AAA'
            ? await price(symbol)
            : MarketQuote(symbol: symbol, currencyCode: 'RUB', price: 4200);

        await expectLater(
          service.refreshPortfolio(
            accountId,
            fetchQuote: load,
            clock: () => refresh,
          ),
          throwsA(isA<MissingPortfolioPrices>()),
        );
        expect(await db.select(db.accountSnapshots).get(), hasLength(1));
        await db
            .into(db.exchangeRates)
            .insert(
              ExchangeRateInDB(
                id: 'rate',
                currencyCode: 'RUB',
                date: first,
                exchangeRate: 0.01,
              ),
            );
        await service.refreshPortfolio(
          accountId,
          fetchQuote: load,
          clock: () => refresh,
        );
        await db.delete(db.exchangeRates).go();
        await (db.update(db.securities)..where((s) => s.id.equals('BBB.ME')))
            .write(const SecuritiesCompanion(currencyId: Value('USD')));
        await (db.update(db.accounts)..where((a) => a.id.equals(accountId)))
            .write(const AccountsCompanion(currencyId: Value('EUR')));
        final saved =
            (await service.getAccountSnapshots(accountId).first).first;
        expect(saved.savedValue, 554);
        expect(
          saved
              .displayCurrency(Currency(code: 'EUR', name: 'Euro', symbol: '€'))
              .code,
          'USD',
        );
        expect(
          saved.positions
              .singleWhere((p) => p.security.id == 'BBB.ME')
              .valuation,
          (
            price: 4200.0,
            rate: 0.01,
            securityCurrency: 'RUB',
            accountCurrency: 'USD',
            inferred: false,
          ),
        );
      },
    );

    test('a snapshot write failure rolls back every security price', () async {
      await db.customStatement(
        "CREATE TRIGGER reject_snapshot BEFORE INSERT ON ferux_snapshot_prices BEGIN SELECT RAISE(ABORT, 'rejected'); END",
      );
      await expectLater(
        service.refreshPortfolio(
          accountId,
          fetchQuote: price,
          clock: () => refresh,
        ),
        throwsA(anything),
      );
      expect(await db.select(db.accountSnapshots).get(), hasLength(1));
      expect(await db.select(db.securityPrices).get(), isEmpty);
      expect(
        (await db.select(db.securities).get()).every(
          (s) => s.currentPrice == 100,
        ),
        isTrue,
      );
    });

    test(
      'preserves basis and cash flows and freezes two intraday valuations',
      () async {
        await db
            .into(db.transactions)
            .insert(
              TransactionInDB(
                id: 'deposit',
                categoryID: 'income',
                date: first.add(const Duration(hours: 1)),
                type: TransactionType.income,
                accountID: accountId,
                value: 10,
                isHidden: false,
              ),
            );
        await service.refreshPortfolio(
          accountId,
          fetchQuote: price,
          clock: () => refresh,
        );
        await service.refreshPortfolio(
          accountId,
          clock: () => refresh.add(const Duration(milliseconds: 600)),
          fetchQuote: (s) async =>
              MarketQuote(symbol: s, currencyCode: 'USD', price: 90),
        );

        final snapshots = await service.getAccountSnapshots(accountId).first;
        expect(snapshots.map((s) => s.savedValue), [760, 564, null]);
        expect(snapshots.first.cash, 130);
        expect(
          snapshots.first.positions.map((p) => p.avgCostPrice),
          unorderedEquals([100, 40]),
        );
        expect((await db.select(db.securityPrices).get()).length, 2);
        expect(
          await service
              .getSnapshotInvestmentContributions(
                accountIds: [accountId],
                minDate: first,
                maxDate: DateTime(2027),
                convertToPreferred: false,
              )
              .first,
          0,
        );

        await service.deleteAccountSnapshot(snapshots.first.id, accountId);
        expect(
          (await service.getAccountSnapshots(accountId).first).first.savedValue,
          564,
        );
        expect(
          await db.customSelect('SELECT * FROM ferux_snapshot_prices').get(),
          hasLength(2),
        );
      },
    );

    test('one bad quote leaves all prices and snapshots untouched', () async {
      for (final invalid in [
        null,
        const MarketQuote(symbol: 'BBB.ME', currencyCode: 'USD', price: 0),
        const MarketQuote(symbol: 'BBB.ME', currencyCode: 'RUB', price: 27),
        const MarketQuote(symbol: 'OTHER', currencyCode: 'USD', price: 27),
      ]) {
        await expectLater(
          service.refreshPortfolio(
            accountId,
            clock: () => refresh,
            fetchQuote: (s) async => s == 'AAA' ? await price(s) : invalid,
          ),
          throwsA(isA<MissingPortfolioPrices>()),
        );
      }
      expect(await db.select(db.securityPrices).get(), isEmpty);
      expect(
        (await db.select(db.securities).get()).every(
          (s) => s.currentPrice == 100,
        ),
        isTrue,
      );
      expect(await db.select(db.accountSnapshots).get(), hasLength(1));
    });

    test(
      'security edit during network request invalidates stale response',
      () async {
        await expectLater(
          service.refreshPortfolio(
            accountId,
            clock: () => refresh,
            fetchQuote: (s) async {
              if (s == 'AAA') {
                await (db.update(db.securities)..where((t) => t.id.equals(s)))
                    .write(const SecuritiesCompanion(ticker: Value('NEW')));
              }
              return price(s);
            },
          ),
          throwsA(isA<PortfolioChanged>()),
        );
        expect(await db.select(db.securityPrices).get(), isEmpty);
      },
    );
  });

  group('portfolio snapshots', () {
    test('store the declared cash alongside the positions', () async {
      await insertAccount('acc-cash', AccountTrackingMode.holdings);
      await insertSecurity('sec-cash', currentPrice: 10);

      await saveSnapshot(
        accountId: 'acc-cash',
        date: DateTime(2026, 1, 1),
        cash: 1664,
        positions: [(securityId: 'sec-cash', quantity: 2, avgCostPrice: 40)],
      );

      var snapshot =
          (await service.getAccountSnapshots('acc-cash').first).single;
      expect(snapshot.cash, 1664);

      // Editing replaces the cash as well.
      await saveSnapshot(
        accountId: 'acc-cash',
        date: DateTime(2026, 1, 1),
        cash: -72,
        replaceSnapshotId: snapshot.id,
        positions: [(securityId: 'sec-cash', quantity: 2, avgCostPrice: 40)],
      );

      snapshot = (await service.getAccountSnapshots('acc-cash').first).single;
      expect(snapshot.cash, -72);
    });

    test('an empty portfolio can still declare cash', () async {
      await insertAccount('acc-cash-only', AccountTrackingMode.holdings);

      await saveSnapshot(
        accountId: 'acc-cash-only',
        date: DateTime(2026, 1, 1),
        cash: 500,
        positions: const [],
      );

      final snapshot =
          (await service.getAccountSnapshots('acc-cash-only').first).single;
      expect(snapshot.isEmpty, isTrue);
      expect(snapshot.cash, 500);
    });

    test('mirror the latest snapshot into the holdings', () async {
      await insertAccount('acc-h2', AccountTrackingMode.holdings);
      await insertSecurity('sec-h2', currentPrice: 10);

      await saveSnapshot(
        accountId: 'acc-h2',
        date: DateTime(2026, 1, 1),
        positions: [(securityId: 'sec-h2', quantity: 2, avgCostPrice: 40)],
      );
      await saveSnapshot(
        accountId: 'acc-h2',
        date: DateTime(2026, 2, 1),
        positions: [(securityId: 'sec-h2', quantity: 5, avgCostPrice: 42)],
      );

      var holding = await service.getHolding('acc-h2', 'sec-h2').first;
      expect(holding, isNotNull);
      expect(holding!.quantity, 5);
      expect(holding.avgCostPrice, 42);

      // Deleting the latest snapshot realigns with the previous one.
      final febId = (await service.getAccountSnapshots('acc-h2').first)
          .firstWhere((s) => s.date == DateTime(2026, 2, 1))
          .id;
      await service.deleteAccountSnapshot(febId, 'acc-h2');
      holding = await service.getHolding('acc-h2', 'sec-h2').first;
      expect(holding, isNotNull);
      expect(holding!.quantity, 2);
      expect(holding.avgCostPrice, 40);

      // Deleting the last snapshot removes the holding entirely.
      final janId =
          (await service.getAccountSnapshots('acc-h2').first).single.id;
      await service.deleteAccountSnapshot(janId, 'acc-h2');
      holding = await service.getHolding('acc-h2', 'sec-h2').first;
      expect(holding, isNull);
    });

    test(
      'a security dropped from the latest snapshot is no longer held',
      () async {
        await insertAccount('acc-m', AccountTrackingMode.holdings);
        await insertSecurity('sec-a', currentPrice: 10);
        await insertSecurity('sec-b', currentPrice: 20);

        // Jan: two positions.
        await saveSnapshot(
          accountId: 'acc-m',
          date: DateTime(2026, 1, 1),
          positions: [
            (securityId: 'sec-a', quantity: 3, avgCostPrice: 10),
            (securityId: 'sec-b', quantity: 4, avgCostPrice: 20),
          ],
        );
        // Feb: only sec-a remains (sec-b was dropped -> sold).
        await saveSnapshot(
          accountId: 'acc-m',
          date: DateTime(2026, 2, 1),
          positions: [(securityId: 'sec-a', quantity: 3, avgCostPrice: 10)],
        );

        // Current holdings mirror the latest snapshot: only sec-a is held.
        expect(await service.getHolding('acc-m', 'sec-a').first, isNotNull);
        expect(await service.getHolding('acc-m', 'sec-b').first, isNull);

        await insertPricePoint('sec-a', 10, DateTime(2026, 1, 1));
        await insertPricePoint('sec-b', 20, DateTime(2026, 1, 1));

        // In January both were held.
        final janVals = await service
            .getHoldingValuationsAtDate(DateTime(2026, 1, 15))
            .first;
        expect(
          janVals.where((v) => v.accountId == 'acc-m' && v.market > 0).length,
          2,
        );

        // In February only sec-a is held (sec-b absent -> quantity 0).
        final febVals = await service
            .getHoldingValuationsAtDate(DateTime(2026, 2, 15))
            .first;
        expect(
          febVals.where((v) => v.accountId == 'acc-m' && v.market > 0).length,
          1,
        );
      },
    );

    test('an empty snapshot clears the holdings', () async {
      await insertAccount('acc-e', AccountTrackingMode.holdings);
      await insertSecurity('sec-e', currentPrice: 10);

      await saveSnapshot(
        accountId: 'acc-e',
        date: DateTime(2026, 1, 1),
        positions: [(securityId: 'sec-e', quantity: 2, avgCostPrice: 10)],
      );
      expect(await service.getHolding('acc-e', 'sec-e').first, isNotNull);

      // A later empty snapshot means "nothing held from this date on".
      await saveSnapshot(
        accountId: 'acc-e',
        date: DateTime(2026, 2, 1),
        positions: const [],
      );
      expect(await service.getHolding('acc-e', 'sec-e').first, isNull);
    });

    test(
      'snapshot contributions count only positive cost-basis changes',
      () async {
        await insertAccount('acc-c', AccountTrackingMode.holdings);
        await insertSecurity('sec-ca', currentPrice: 500);
        await insertSecurity('sec-cb', currentPrice: 500);

        await saveSnapshot(
          accountId: 'acc-c',
          date: DateTime(2026, 1, 1),
          positions: [
            (securityId: 'sec-ca', quantity: 10, avgCostPrice: 10),
            (securityId: 'sec-cb', quantity: 10, avgCostPrice: 10),
          ],
        );
        await saveSnapshot(
          accountId: 'acc-c',
          date: DateTime(2026, 2, 1),
          positions: [
            (securityId: 'sec-ca', quantity: 20, avgCostPrice: 10),
            (securityId: 'sec-cb', quantity: 5, avgCostPrice: 10),
          ],
        );
        await saveSnapshot(
          accountId: 'acc-c',
          date: DateTime(2026, 3, 1),
          positions: [
            (securityId: 'sec-ca', quantity: 20, avgCostPrice: 10),
            (securityId: 'sec-cb', quantity: 15, avgCostPrice: 10),
          ],
        );

        final contributions = await service
            .getSnapshotInvestmentContributions(
              accountIds: const ['acc-c'],
              minDate: DateTime(2026, 2, 1),
              maxDate: DateTime(2026, 3, 1),
              convertToPreferred: false,
            )
            .first;

        // +100 in sec-ca in February and +100 in sec-cb in March. The sale
        // and the securities' unrelated market price do not affect the result.
        expect(contributions, closeTo(200, 0.001));
      },
    );

    test('snapshot contributions respect account and date filters', () async {
      for (final id in ['acc-f1', 'acc-f2']) {
        await insertAccount(id, AccountTrackingMode.holdings);
      }
      await insertSecurity('sec-f', currentPrice: 10);

      for (final id in ['acc-f1', 'acc-f2']) {
        await saveSnapshot(
          accountId: id,
          date: DateTime(2026, 1, 1),
          positions: [(securityId: 'sec-f', quantity: 10, avgCostPrice: 10)],
        );
        await saveSnapshot(
          accountId: id,
          date: DateTime(2026, 2, 1),
          positions: [(securityId: 'sec-f', quantity: 20, avgCostPrice: 10)],
        );
      }

      final selected = await service
          .getSnapshotInvestmentContributions(
            accountIds: const ['acc-f1'],
            minDate: DateTime(2026, 2, 1),
            maxDate: DateTime(2026, 2, 28),
            convertToPreferred: false,
          )
          .first;
      final outsideRange = await service
          .getSnapshotInvestmentContributions(
            accountIds: const ['acc-f1', 'acc-f2'],
            minDate: DateTime(2026, 3, 1),
            maxDate: DateTime(2026, 3, 31),
            convertToPreferred: false,
          )
          .first;

      expect(selected, closeTo(100, 0.001));
      expect(outsideRange, 0);
    });
  });
}
