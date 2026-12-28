import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart' show DateUtils;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/utils/converters/date_converters.dart';
import 'package:monekin/core/database/utils/drift_utils.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:monekin/core/utils/uuid.dart';
import 'package:rxdart/rxdart.dart';

import '../../../models/transaction/transaction_type.enum.dart';

part 'transaction_links.dart';

class TransactionQueryStatResult {
  int numberOfRes;
  double valueSum;

  TransactionQueryStatResult({
    required this.numberOfRes,
    required this.valueSum,
  });
}

typedef TransactionQueryOrderBy =
    OrderBy Function(
      Transactions transaction,
      Accounts account,
      Currencies accountCurrency,
      Accounts receivingAccount,
      Currencies receivingAccountCurrency,
      Categories c,
      Categories,
    );

class MissingTransactionException implements Exception {
  const MissingTransactionException();
}

class StalePaymentException implements Exception {
  const StalePaymentException();
}

class RecurringTradeRateException implements Exception {
  const RecurringTradeRateException();
}

class InvalidTransactionCategoryException implements Exception {
  const InvalidTransactionCategoryException();
}

typedef _TradePosition = ({String accountId, String securityId});
typedef _PositionShortfalls = Map<_TradePosition, Map<String, double>>;

/// Builds the transaction to post when paying [transaction] on [datetime].
///
/// For recurrent security trades the cash amount stays fixed and the quantity
/// is resized with [securityPrice] (in the security currency), converted to the
/// account currency with [securityToAccountRate].
TransactionInDB buildAcceptedTransaction(
  MoneyTransaction transaction, {
  required DateTime datetime,
  double? securityPrice,
  double securityToAccountRate = 1,
}) {
  const nullValue = Value(null);

  final resizeTrade =
      transaction.recurrentInfo.isRecurrent &&
      transaction.securityID != null &&
      securityPrice != null &&
      securityPrice > 0;

  return transaction.copyWith(
    date: datetime,
    quantity: resizeTrade
        ? Value(
            (transaction.quantity ?? 0).sign *
                transaction.value.abs() /
                (securityPrice * securityToAccountRate),
          )
        : const Value.absent(),
    pricePerUnit: resizeTrade ? Value(securityPrice) : const Value.absent(),
    status: Value(
      transaction.recurrentInfo.isRecurrent ? transaction.status : null,
    ),
    id: transaction.recurrentInfo.isRecurrent ? generateUUID() : transaction.id,

    // The payment itself is a one-off.
    intervalEach: nullValue,
    intervalPeriod: nullValue,
    endDate: nullValue,
    remainingTransactions: nullValue,
  );
}

class TransactionService {
  final AppDB db;

  TransactionService._(this.db)
    : _rates = ExchangeRateService.instance,
      _holdings = HoldingService.instance;
  final HoldingService _holdings;
  final ExchangeRateService _rates;
  static final TransactionService instance = TransactionService._(
    AppDB.instance,
  );

  /// Creates a service bound to a specific (test) database.
  @visibleForTesting
  TransactionService.forTesting(this.db)
    : _rates = ExchangeRateService.forTesting(db),
      _holdings = HoldingService.forTesting(db);

  Future<TransactionInDB?> _storedTransaction(String id) => (db.select(
    db.transactions,
  )..where((row) => row.id.equals(id))).getSingleOrNull();

  /// Capture the pre-edit state once, before the first write to each pair.
  Future<void> _rememberPosition(
    _PositionShortfalls positions,
    TransactionInDB? row,
  ) async {
    if (row == null || !row.type.isInvestment) return;
    final securityId = row.securityID;
    if (securityId == null) return;

    final key = (accountId: row.accountID, securityId: securityId);
    if (positions.containsKey(key)) return;
    positions[key] = await _holdings.saleShortfalls(row.accountID, securityId);
  }

  Future<void> _refreshPositions(_PositionShortfalls positions) async {
    if (positions.isEmpty) return;

    // Validate posted sales in both modes. Only ledger accounts derive their
    // visible positions from trades. Other accounts mirror a saved snapshot.
    final accountIds = positions.keys.map((p) => p.accountId).toSet();
    final accounts =
        await (db.select(db.accounts)..where(
              (account) =>
                  account.id.isIn(accountIds) &
                  account.trackingMode.equalsValue(
                    AccountTrackingMode.transactions,
                  ),
            ))
            .get();
    final ledgerAccounts = accounts.map((a) => a.id).toSet();

    for (final entry in positions.entries) {
      final position = entry.key;
      await _holdings.recomputeHolding(
        accountId: position.accountId,
        securityId: position.securityId,
        previousShortfalls: entry.value,
        updateHolding: ledgerAccounts.contains(position.accountId),
      );
    }
  }

  Future<int> insertTransaction(TransactionInDB transaction) =>
      db.transaction(() => _writeTransaction(transaction, isEdit: false));

  Future<int> updateTransaction(TransactionInDB transaction) =>
      db.transaction(() => _writeTransaction(transaction, isEdit: true));

  Future<void> updateTransactions(Iterable<TransactionInDB> transactions) {
    return db.transaction(() async {
      final positions = _PositionShortfalls();
      for (final row in transactions) {
        if (row.categoryID != null && !row.type.isIncomeOrExpense) {
          throw const InvalidTransactionCategoryException();
        }

        final updated = await _writeTransaction(
          row,
          isEdit: true,
          batchPositions: positions,
        );
        if (updated == 0) throw const MissingTransactionException();
      }

      await _refreshPositions(positions);
    });
  }

  Future<int> updateStatus(String id, TransactionStatus? status) {
    return db.transaction(() async {
      final current = await _storedTransaction(id);
      if (current == null) return 0;

      return _writeTransaction(
        current.copyWith(status: Value(status)),
        isEdit: true,
        previous: current,
      );
    });
  }

  /// An account may become savings after a transaction was recorded.
  /// Allow cancelling a pending item or editing historical metadata, while
  /// preventing a new posting or a change to an existing debit or credit.
  bool _canKeepSavingsEntry(TransactionInDB? old, TransactionInDB next) {
    if (old == null ||
        old.accountID != next.accountID ||
        old.type != next.type ||
        old.value != next.value) {
      return false;
    }

    if (next.status == TransactionStatus.voided) return true;
    if (old.intervalPeriod != null && next.intervalPeriod != null) return true;
    return old.date.isAtSameMomentAs(next.date) &&
        old.intervalPeriod == next.intervalPeriod &&
        old.status == next.status;
  }

  static bool _isPostedTrade(TransactionInDB row) =>
      row.type.isInvestment &&
      row.securityID != null &&
      row.intervalPeriod == null &&
      row.status != TransactionStatus.pending &&
      row.status != TransactionStatus.voided;

  Future<void> _validateTradePosting(
    TransactionInDB? previous,
    TransactionInDB next,
  ) async {
    if (!_isPostedTrade(next)) return;

    // A correction to an existing trade keeps its account, instrument and
    // direction. Accepting a pending occurrence always posts a new cash flow.
    final sameTrade =
        previous != null &&
        _isPostedTrade(previous) &&
        previous.accountID == next.accountID &&
        previous.securityID == next.securityID &&
        previous.quantity?.sign == next.quantity?.sign;

    // A restored trade may already have a posting status before its due date.
    // Reconciliation still needs a date check even if the date did not change.
    if (sameTrade &&
        previous.date.isAtSameMomentAs(next.date) &&
        previous.status != next.status &&
        next.status == TransactionStatus.reconciled) {
      HoldingService.validateTradeDate(next.date);
      return;
    }

    await _holdings.validateTradePosting(
      next.accountID,
      next.date,
      previouslyPostedAt: sameTrade ? previous.date : null,
    );
  }

  Future<int> _writeTransaction(
    TransactionInDB transaction, {
    required bool isEdit,
    PurchaseReceipt? purchaseReceipt,
    _PositionShortfalls? batchPositions,
    TransactionInDB? previous,
  }) async {
    if (isEdit) {
      previous ??= await _storedTransaction(transaction.id);
      if (previous == null) return 0;
    }

    await _validateTradePosting(previous, transaction);

    if (transaction.type.isIncomeOrExpense || purchaseReceipt != null) {
      final account = await (db.select(
        db.accounts,
      )..where((row) => row.id.equals(transaction.accountID))).getSingle();
      if (account.isSaving && !_canKeepSavingsEntry(previous, transaction)) {
        throw const SavingsAccountException();
      }

      if (purchaseReceipt != null &&
          (transaction.type != TransactionType.expense ||
              !transaction.value.isFinite ||
              transaction.value >= 0 ||
              !purchaseReceipt.amount.isFinite ||
              purchaseReceipt.amount <= 0 ||
              purchaseReceipt.currency.code == account.currencyId)) {
        throw ArgumentError('Invalid foreign-currency expense');
      }
    }

    if (isEdit &&
        transaction.intervalPeriod != null &&
        await hasLinks(transaction.id).getSingle()) {
      throw const LinkedRecurrenceException();
    }

    final positions = batchPositions ?? _PositionShortfalls();
    await _rememberPosition(positions, previous);
    await _rememberPosition(positions, transaction);

    final int result;
    if (isEdit) {
      final updated = await db.update(db.transactions).replace(transaction);
      result = updated ? 1 : 0;
    } else {
      result = await db.into(db.transactions).insert(transaction);
    }

    if (batchPositions == null) await _refreshPositions(positions);

    db.markTablesUpdated([db.accounts]);
    return result;
  }

  Future<void> saveTransactionWithDetails(
    TransactionInDB transaction, {
    required bool isEdit,
    required List<String> tagIds,
    PurchaseReceipt? purchaseReceipt,
    String? parentId,
  }) {
    return db.transaction(() async {
      final result = await _writeTransaction(
        transaction,
        isEdit: isEdit,
        purchaseReceipt: purchaseReceipt,
      );

      if (isEdit) {
        if (result == 0) throw const MissingTransactionException();

        await (db.delete(
          db.transactionTags,
        )..where((tag) => tag.transactionID.equals(transaction.id))).go();
      } else if (parentId != null) {
        await linkTransactions(parentId, [transaction.id]);
      }

      await db.batch((batch) {
        batch.insertAll(db.transactionTags, [
          for (final tagId in tagIds.toSet())
            TransactionTag(transactionID: transaction.id, tagID: tagId),
        ]);
      });

      if (purchaseReceipt != null) {
        await db.customUpdate(
          '''
          INSERT INTO ferux_transactions
            (transaction_id, currency_code, original_amount, estimated)
          VALUES (?, ?, ?, ?)
          ON CONFLICT(transaction_id) DO UPDATE SET
            currency_code = excluded.currency_code,
            original_amount = excluded.original_amount,
            estimated = excluded.estimated
          ''',
          variables: [
            Variable.withString(transaction.id),
            Variable.withString(purchaseReceipt.currency.code),
            Variable<double>(purchaseReceipt.amount),
            Variable.withInt(purchaseReceipt.estimatedCharge ? 1 : 0),
          ],
          updates: {db.transactions},
        );
      } else if (isEdit) {
        await db.customUpdate(
          'DELETE FROM ferux_transactions WHERE transaction_id = ?',
          variables: [Variable.withString(transaction.id)],
          updates: {db.transactions},
        );
      }
    });
  }

  /// The confirmation dialog can outlive the occurrence it was opened for.
  Future<void> acceptPayment(
    MoneyTransaction source, {
    required DateTime datetime,
    double? securityPrice,
    double? securityToAccountRate,
  }) {
    return db.transaction(() async {
      final rows = await db
          .getTransactionsWithFullData(
            predicate: (row, _, _, _, _, _, _) => row.id.equals(source.id),
            limit: (_, _, _, _, _, _, _) => Limit(1, null),
          )
          .get();
      final current = rows.singleOrNull;
      if (current == null || current != source) {
        throw const StalePaymentException();
      }

      final rate = await _paymentRate(
        current,
        securityPrice,
        securityToAccountRate,
      );
      final payment = buildAcceptedTransaction(
        current,
        datetime: datetime,
        securityPrice: securityPrice,
        securityToAccountRate: rate,
      );
      if (current.recurrentInfo.isNoRecurrent) {
        final updated = await _writeTransaction(
          payment,
          isEdit: true,
          previous: current,
        );
        if (updated != 1) throw const StalePaymentException();
        return;
      }

      await _loadPurchaseReceipts(rows);
      await saveTransactionWithDetails(
        payment,
        isEdit: false,
        tagIds: current.tags.map((tag) => tag.id).toList(),
        purchaseReceipt: current.purchaseReceipt,
      );

      final changed = current.isOnLastPayment
          ? await deleteTransaction(current.id)
          : await setTransactionNextPayment(current);
      if (changed != 1) throw const StalePaymentException();
    });
  }

  Future<double> _paymentRate(
    MoneyTransaction source,
    double? price,
    double? rate,
  ) async {
    final securityId = source.securityID;
    if (source.recurrentInfo.isNoRecurrent ||
        securityId == null ||
        price == null ||
        price <= 0) {
      return 1;
    }

    final security = await (db.select(
      db.securities,
    )..where((row) => row.id.equals(securityId))).getSingle();
    if (security.currencyId == source.account.currencyId) return 1;
    if (rate == null || !rate.isFinite || rate <= 0) {
      throw const RecurringTradeRateException();
    }
    return rate;
  }

  /// Updates a recurrent transaction to its next payment iteration.
  ///
  /// This function updates a given recurrent transaction by advancing its date
  /// to the next scheduled payment and decrementing the remaining iterations count,
  /// if applicable. The updated transaction is then saved to the database.
  Future<int> setTransactionNextPayment(MoneyTransaction transaction) {
    int? remainingIterations =
        transaction.recurrentInfo.ruleRecurrentLimit!.remainingIterations;

    return updateTransaction(
      transaction.copyWith(
        date: transaction.followingDateToNext,
        remainingTransactions: remainingIterations != null
            ? Value(remainingIterations - 1)
            : const Value(null),
      ),
    );
  }

  Future<int> deleteTransaction(String transactionId) =>
      deleteTransactions([transactionId]);

  Future<int> deleteTransactions(Iterable<String> transactionIds) {
    return db.transaction(() async {
      final positions = _PositionShortfalls();
      final ids = transactionIds.toSet();
      var deleted = 0;
      for (final transactionId in ids) {
        final tx = await _storedTransaction(transactionId);
        if (tx == null && ids.length > 1) {
          throw const MissingTransactionException();
        }

        await _rememberPosition(positions, tx);
        await db.customUpdate(
          'DELETE FROM ferux_transaction_links WHERE child_id = ? OR parent_id = ?',
          variables: [
            Variable.withString(transactionId),
            Variable.withString(transactionId),
          ],
        );
        await db.customUpdate(
          'DELETE FROM ferux_transactions WHERE transaction_id = ?',
          variables: [Variable.withString(transactionId)],
        );

        deleted += await (db.delete(
          db.transactions,
        )..where((tbl) => tbl.id.equals(transactionId))).go();
      }

      await _refreshPositions(positions);
      db.markTablesUpdated([db.accounts]);
      return deleted;
    });
  }

  Stream<List<MoneyTransaction>> getTransactionsFromPredicate({
    Expression<bool> Function(
      Transactions,
      Accounts,
      Currencies,
      Accounts,
      Currencies,
      Categories,
      Categories,
    )?
    predicate,
    OrderBy Function(
      Transactions transaction,
      Accounts account,
      Currencies accountCurrency,
      Accounts receivingAccount,
      Currencies receivingAccountCurrency,
      Categories c,
      Categories,
    )?
    orderBy,
    int? limit,
    int? offset,
  }) {
    return db
        .getTransactionsWithFullData(
          predicate: predicate,
          orderBy: orderBy,
          limit: (t, a, accountCurrency, ra, receivingAccountCurrency, c, pc) =>
              Limit(limit ?? -1, offset),
        )
        .watch()
        .asyncMap(_loadPurchaseReceipts);
  }

  Future<List<MoneyTransaction>> _loadPurchaseReceipts(
    List<MoneyTransaction> transactions,
  ) async {
    final expenses = {
      for (final transaction in transactions)
        if (transaction.type == TransactionType.expense)
          transaction.id: transaction,
    };

    for (final ids in expenses.keys.slices(500)) {
      final placeholders = List.filled(ids.length, '?').join(', ');
      final rows = await db.customSelect('''
        SELECT receipt.*, currency.name, currency.symbol, currency.decimalPlaces
        FROM ferux_transactions receipt
        LEFT JOIN currencies currency ON currency.code = receipt.currency_code
        WHERE receipt.transaction_id IN ($placeholders)
        ''', variables: ids.map(Variable.withString).toList()).get();

      for (final row in rows) {
        final code = row.read<String>('currency_code');
        expenses[row.read<String>('transaction_id')]!.purchaseReceipt =
            PurchaseReceipt(
              amount: row.read<double>('original_amount'),
              currency: Currency(
                code: code,
                name: row.readNullable<String>('name') ?? code,
                symbol: row.readNullable<String>('symbol') ?? code,
                decimalPlaces: row.readNullable<int>('decimalPlaces') ?? 2,
              ),
              estimatedCharge: row.read<int>('estimated') == 1,
            );
      }
    }

    return transactions;
  }

  /// Get transactions from the DB based on some filters.
  ///
  /// By default, the transactions will be returned ordered by date
  Stream<List<MoneyTransaction>> getTransactions({
    TransactionFilterSet? filters,
    bool onlyPosted = false,
    TransactionQueryOrderBy? orderBy,
    int? limit,
    int? offset,
  }) {
    return getTransactionsFromPredicate(
      predicate: (filters ?? const TransactionFilterSet())
          .toTransactionExpression(onlyPosted: onlyPosted),
      orderBy:
          orderBy ??
          (p0, p1, p2, p3, p4, p5, p6) => OrderBy([
            OrderingTerm(expression: p0.date, mode: OrderingMode.desc),
          ]),
      limit: limit,
      offset: offset,
    );
  }

  /// Matches the transactions that the user has not settled yet: the ones dated
  /// in the future, any recurrency rule (whose date is always its next payment)
  /// and anything explicitly marked as pending.
  ///
  /// Only the form forces future transactions to be pending. The date check
  /// stays as a safety net for the ones that get another status (swipe actions,
  /// bulk edit, CSV import).
  static Expression<bool> _isPendingToSettle(Transactions t, DateTime now) =>
      t.date.isBiggerThanValue(now) |
      t.intervalPeriod.isNotNull() |
      (t.status.isNotNull() & t.status.equalsValue(TransactionStatus.pending));

  /// Like [getTransactions], but restricted to the transactions that the user
  /// still has to settle (`settled: false`) or to the ones already settled
  /// (`settled: true`). Both sides are complementary, so together they return
  /// the same rows as [getTransactions].
  ///
  /// Unsettled transactions are returned oldest-first by default, so that the
  /// most urgent payment comes first.
  Stream<List<MoneyTransaction>> getTransactionsBySettlement({
    required bool settled,
    TransactionFilterSet? filters,
    TransactionQueryOrderBy? orderBy,
    int? limit,
  }) {
    // The current time is part of the query, so it is refreshed each time the
    // transactions change. Otherwise, a transaction created after the stream
    // started would be dated in its "future" and wrongly shown as unsettled.
    return db
        .tableUpdates(TableUpdateQuery.onTable(db.transactions))
        .startWith(const <TableUpdate>{})
        .switchMap((_) {
          final now = DateTime.now();

          return getTransactionsFromPredicate(
            predicate: (filters ?? const TransactionFilterSet())
                .toTransactionExpression(
                  extraFilters: (t, a, ac, ra, rac, c, pc) => [
                    settled
                        ? _isPendingToSettle(t, now).not()
                        : _isPendingToSettle(t, now),
                  ],
                ),
            orderBy:
                orderBy ??
                (p0, p1, p2, p3, p4, p5, p6) => OrderBy([
                  OrderingTerm(
                    expression: p0.date,
                    mode: settled ? OrderingMode.desc : OrderingMode.asc,
                  ),
                ]),
            limit: limit,
          );
        });
  }

  Stream<int> countTransactions({
    TransactionFilterSet filters = const TransactionFilterSet(),
    bool onlyPosted = false,
    bool convertToPreferredCurrency = true,
    DateTime? exchDate,
  }) {
    return _countTransactions(
      predicate: filters,
      onlyPosted: onlyPosted,
      convertToPreferredCurrency: convertToPreferredCurrency,
      exchDate: exchDate,
    ).map((event) => event.numberOfRes);
  }

  Stream<double> getTransactionsValueBalance({
    TransactionFilterSet filters = const TransactionFilterSet(),
    bool convertToPreferredCurrency = true,
    DateTime? exchDate,
    bool includeMaxDate = false,
  }) {
    return _countTransactions(
      predicate: filters,
      onlyPosted: true,
      includeMaxDate: includeMaxDate,
      convertToPreferredCurrency: convertToPreferredCurrency,
      exchDate: exchDate,
    ).map((event) => event.valueSum);
  }

  /// Gross amount spent buying securities (investment-type transactions with
  /// a negative value), returned as a positive number. Sells are excluded, so
  /// unlike [getTransactionsValueBalance] this isn't netted against proceeds
  /// from selling other positions.
  Stream<double> getInvestmentBuyVolume({
    required TransactionFilterSet filters,
    bool convertToPreferredCurrency = true,
    DateTime? exchDate,
  }) {
    final rateDay = const DateTypeConverter().toSql(exchDate ?? DateTime.now());

    final predicate = filters
        .copyWith(transactionTypes: [TransactionType.investment])
        .toTransactionExpression(
          onlyPosted: true,
          extraFilters: (t, account, accountCurrency, ra, raCurrency, c, pc) =>
              [t.value.isSmallerThanValue(0)],
        );

    return db
        .countTransactions(predicate: predicate, rateDay: rateDay)
        .watchSingle()
        .map(
          (res) =>
              (convertToPreferredCurrency ? res.sumInPrefCurrency : res.sum)
                  .abs(),
        );
  }

  Stream<TransactionQueryStatResult> _countTransactions({
    TransactionFilterSet predicate = const TransactionFilterSet(),
    bool onlyPosted = false,
    bool includeMaxDate = false,
    bool convertToPreferredCurrency = true,
    DateTime? exchDate,
  }) {
    final rateDay = const DateTypeConverter().toSql(exchDate ?? DateTime.now());

    if (predicate.transactionTypes == null ||
        predicate.transactionTypes!
            .map((e) => e.index)
            .contains(TransactionType.transfer.index)) {
      // Transfers need origin/destination split; other types use a straight SUM in
      // `countTransactions`. When types are unspecified, include investment so
      // callers get one balance stream covering every non-transfer type.
      return Rx.combineLatest(
        [
          // INCOME, EXPENSE, AND INVESTMENT (non-transfer ledger)
          db
              .countTransactions(
                predicate: predicate
                    .copyWith(
                      transactionTypes:
                          predicate.transactionTypes
                              ?.whereNot(
                                (element) =>
                                    element.index ==
                                    TransactionType.transfer.index,
                              )
                              .toList() ??
                          [
                            TransactionType.income,
                            TransactionType.expense,
                            TransactionType.investment,
                          ],
                    )
                    .toTransactionExpression(
                      onlyPosted: onlyPosted,
                      includeMaxDate: includeMaxDate,
                    ),
                rateDay: rateDay,
              )
              .watchSingle(),

          // TRANSFERS FROM ORIGIN ACCOUNTS
          db
              .countTransactions(
                predicate: predicate
                    .copyWith(
                      transactionTypes: [TransactionType.transfer],
                      includeReceivingAccountsInAccountFilters: false,
                    )
                    .toTransactionExpression(
                      onlyPosted: onlyPosted,
                      includeMaxDate: includeMaxDate,
                    ),
                rateDay: rateDay,
              )
              .watchSingle(),

          // TRANSFERS FROM DESTINY ACCOUNTS
          db
              .countTransactions(
                predicate: predicate
                    .copyWith(
                      transactionTypes: [TransactionType.transfer],
                      accountsIDs: null,
                    )
                    .toTransactionExpression(
                      onlyPosted: onlyPosted,
                      includeMaxDate: includeMaxDate,
                      extraFilters:
                          (
                            transaction,
                            account,
                            accountCurrency,
                            receivingAccount,
                            receivingAccountCurrency,
                            c,
                            p6,
                          ) => [
                            if (predicate.accountsIDs != null)
                              transaction.receivingAccountID.isIn(
                                predicate.accountsIDs!,
                              ),
                          ],
                    ),
                rateDay: rateDay,
              )
              .watchSingle(),
        ],
        (res) {
          return TransactionQueryStatResult(
            numberOfRes: res[0].transactionsNumber + res[1].transactionsNumber,
            valueSum: convertToPreferredCurrency
                ? res[0].sumInPrefCurrency -
                      res[1].sumInPrefCurrency +
                      res[2].sumInDestinyInPrefCurrency
                : res[0].sum - res[1].sum + res[2].sumInDestiny,
          );
        },
      );
    }

    // If we should not take into account transfers, we just return the normal sum
    return db
        .countTransactions(
          predicate: predicate.toTransactionExpression(
            onlyPosted: onlyPosted,
            includeMaxDate: includeMaxDate,
          ),
          rateDay: rateDay,
        )
        .watchSingle()
        .map(
          (event) => TransactionQueryStatResult(
            numberOfRes: event.transactionsNumber,
            valueSum: convertToPreferredCurrency
                ? event.sumInPrefCurrency
                : event.sum,
          ),
        );
  }

  Stream<MoneyTransaction?> getTransactionById(String id) {
    return getTransactionsFromPredicate(
      predicate: (transaction, a, ac, ra, rac, c, pc) =>
          transaction.id.equals(id),
      limit: 1,
    ).map((transactions) => transactions.firstOrNull);
  }

  Stream<bool> checkIfCreateTransactionIsPossible() {
    return AccountService.instance
        .getAccounts(
          predicate: (acc, curr) => buildDriftExpr([
            acc.isSaving.equals(false),
            acc.closingDate.isNull(),
          ]),
          limit: 1,
        )
        .map((event) => event.isNotEmpty);
  }
}
