import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';

class VacationReportService {
  VacationReportService._(this._transactions);
  static final instance = VacationReportService._(TransactionService.instance);

  @visibleForTesting
  VacationReportService.forTesting(this._transactions);

  final TransactionService _transactions;

  /// A charge is negative in the ledger. A refund reduces the total.
  static double totalSpend(Iterable<MoneyTransaction> expenses) =>
      expenses.fold(
        0.0,
        (total, expense) => total - expense.currentValueInPreferredCurrency,
      );

  Stream<List<MoneyTransaction>> watchTripExpenses(String tagId) =>
      _watchExpenses(tagId, linked: true);

  /// The standard ledger falls back to 1 when a rate is absent. A trip total
  /// should flag those currencies before combining unlike amounts.
  Stream<List<String>> watchMissingRateCodes(Iterable<String> currencies) {
    final needed = currencies.toSet();
    if (needed.isEmpty) return Stream.value(const []);

    final db = _transactions.db;
    return db
        .customSelect(
          '''
      SELECT settingValue AS code FROM userSettings WHERE settingKey = ?
      UNION
      SELECT c.code FROM currencies c
      WHERE (
        SELECT exchangeRate FROM exchangeRates
        WHERE currencyCode = c.code AND date <= DATE('now')
        ORDER BY date DESC LIMIT 1
      ) > 0
      ''',
          variables: [Variable.withString(SettingKey.preferredCurrency.name)],
          readsFrom: {db.userSettings, db.currencies, db.exchangeRates},
        )
        .watch()
        .map((rows) {
          final quoted = rows
              .map((row) => row.readNullable<String>('code'))
              .toSet();
          return needed.where((code) => !quoted.contains(code)).toList()
            ..sort();
        });
  }

  Stream<List<MoneyTransaction>> watchUnlinkedExpenses(
    String tagId, {
    String? search,
    int limit = 40,
  }) => _watchExpenses(tagId, linked: false, search: search, limit: limit);

  Stream<List<MoneyTransaction>> _watchExpenses(
    String tagId, {
    required bool linked,
    String? search,
    int? limit,
  }) {
    // Trip dates control automatic tagging. A flight booked earlier still counts.
    final db = _transactions.db;
    final links = db.transactionTags;
    final tagged = db.selectOnly(links)
      ..addColumns([links.transactionID])
      ..where(links.tagID.equals(tagId));
    final filter = TransactionFilterSet(
      transactionTypes: const [TransactionType.expense],
      searchValue: search?.trim(),
    );

    return _transactions.getTransactionsFromPredicate(
      predicate: filter.toTransactionExpression(
        onlyPosted: true,
        extraFilters: (transaction, a, ac, ra, rac, c, pc) {
          final hasTag = transaction.id.isInQuery(tagged);
          return [linked ? hasTag : hasTag.not()];
        },
      ),
      orderBy: (transaction, a, ac, ra, rac, c, pc) => OrderBy([
        OrderingTerm.desc(transaction.date),
        OrderingTerm.desc(transaction.id),
      ]),
      limit: limit,
    );
  }
}
