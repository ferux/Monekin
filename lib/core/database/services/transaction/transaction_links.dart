part of 'transaction_service.dart';

typedef LedgerPage = ({List<TransactionRow> rows, int paymentCount});

class TransactionRow {
  const TransactionRow(this.transaction, {this.parent, this.group});

  final MoneyTransaction transaction;
  final MoneyTransaction? parent;
  final TransactionGroup? group;
}

class TransactionGroup {
  const TransactionGroup({
    required this.children,
    required this.nestedIds,
    required this.totals,
    required this.estimated,
    required this.days,
  });

  final List<MoneyTransaction> children;
  final Set<String> nestedIds;
  final Map<CurrencyInDB, double> totals;
  final bool estimated;
  final int days;
}

class LinkedRecurrenceException implements Exception {
  const LinkedRecurrenceException();
}

class SavingsAccountException implements Exception {
  const SavingsAccountException();
}

extension TransactionLinks on TransactionService {
  Expression<bool> _eligibleForLink(Transactions tx, Accounts account) =>
      tx.intervalPeriod.isNull() &
      (account.isSaving.equals(false) |
          tx.type.equalsValue(TransactionType.transfer));

  Selectable<bool> hasLinks(String id) => db
      .customSelect(
        'SELECT EXISTS (SELECT 1 FROM ferux_transaction_links '
        'WHERE child_id = ?1 OR parent_id = ?1) AS linked',
        variables: [Variable.withString(id)],
        readsFrom: {db.transactions},
      )
      .map((row) => row.read<bool>('linked'));

  Future<void> linkTransactions(String parentId, Iterable<String> childIds) {
    final ids = childIds.toSet();
    if (ids.isEmpty || ids.contains(parentId)) {
      throw ArgumentError('Invalid transaction group');
    }

    return db.transaction(() async {
      final members = {parentId, ...ids};
      for (final batch in members.slices(500)) {
        final found =
            await (db.selectOnly(db.transactions)
                  ..addColumns([db.transactions.id])
                  ..join([
                    innerJoin(
                      db.accounts,
                      db.accounts.id.equalsExp(db.transactions.accountID),
                      useColumns: false,
                    ),
                  ])
                  ..where(
                    db.transactions.id.isIn(batch) &
                        _eligibleForLink(db.transactions, db.accounts),
                  ))
                .get();
        if (found.length != batch.length) {
          throw StateError('A transaction is no longer available');
        }
      }

      for (final childId in ids) {
        await db.customUpdate(
          'INSERT INTO ferux_transaction_links (parent_id, child_id) VALUES (?, ?)',
          variables: [
            Variable.withString(parentId),
            Variable.withString(childId),
          ],
          updates: {db.transactions},
        );
      }
    });
  }

  Future<int> unlinkTransaction(String parentId, String childId) {
    return db.customUpdate(
      'DELETE FROM ferux_transaction_links WHERE parent_id = ? AND child_id = ?',
      variables: [Variable.withString(parentId), Variable.withString(childId)],
      updates: {db.transactions},
    );
  }

  Stream<List<MoneyTransaction>> linkCandidates(
    String parentId,
    String search,
    int limit,
  ) {
    return getTransactionsFromPredicate(
      predicate: TransactionFilterSet(searchValue: search)
          .toTransactionExpression(
            extraFilters: (tx, a, ac, ra, rc, c, pc) => [
              tx.id.equals(parentId).not(),
              _eligibleForLink(tx, a),
              const CustomExpression<bool>(
                't.id NOT IN (SELECT child_id FROM ferux_transaction_links '
                'UNION SELECT parent_id FROM ferux_transaction_links)',
              ),
            ],
          ),
      orderBy: (tx, a, ac, ra, rc, c, pc) =>
          OrderBy([OrderingTerm.desc(tx.date)]),
      limit: limit,
    );
  }

  /// Count the query result before same-day payments are nested under a parent.
  Future<LedgerPage> readLedgerPage(List<MoneyTransaction> payments) async {
    final paymentCount = payments.length;
    final rows = await rowsWithLinks(payments);
    return (rows: rows, paymentCount: paymentCount);
  }

  /// Fetch only the edges touching this page. References outside the page
  /// contribute to the group total, but never become extra ledger entries.
  Future<List<TransactionRow>> rowsWithLinks(
    List<MoneyTransaction> page,
  ) async {
    final visible = {for (final tx in page) tx.id: tx};
    final parentIds = <String, String>{};
    for (final ids in visible.keys.slices(400)) {
      final slots = List.filled(ids.length, '?').join(',');
      final rows = await db
          .customSelect(
            'SELECT parent_id, child_id FROM ferux_transaction_links '
            'WHERE parent_id IN ($slots) OR child_id IN ($slots)',
            variables: [...ids, ...ids].map(Variable.withString).toList(),
          )
          .get();
      for (final row in rows) {
        parentIds[row.read<String>('child_id')] = row.read<String>('parent_id');
      }
    }

    if (parentIds.isEmpty) return page.map(TransactionRow.new).toList();

    final all = {...visible};
    final missing = {...parentIds.keys, ...parentIds.values}
      ..removeAll(visible.keys);
    for (final ids in missing.slices(500)) {
      final rows = await db
          .getTransactionsWithFullData(
            predicate: (tx, a, ac, ra, rc, c, pc) => tx.id.isIn(ids),
            limit: (tx, a, ac, ra, rc, c, pc) => Limit(-1, null),
          )
          .get();
      for (final tx in await _loadPurchaseReceipts(rows)) {
        all[tx.id] = tx;
      }
    }

    final children = <String, List<MoneyTransaction>>{};
    final nested = <String>{};
    for (final edge in parentIds.entries) {
      final parent = visible[edge.value];
      final child = all[edge.key];
      if (parent == null || child == null) continue;

      (children[parent.id] ??= []).add(child);
      if (visible.containsKey(child.id) &&
          DateUtils.isSameDay(parent.date, child.date)) {
        nested.add(child.id);
      }
    }

    final result = <TransactionRow>[];
    for (final tx in page) {
      if (nested.contains(tx.id)) continue;
      final linked = children[tx.id];
      result.add(
        TransactionRow(
          tx,
          parent: all[parentIds[tx.id]],
          group: linked == null ? null : await _group(tx, linked, nested),
        ),
      );
    }
    return result;
  }

  Future<TransactionGroup> _group(
    MoneyTransaction parent,
    List<MoneyTransaction> children,
    Set<String> nested,
  ) async {
    children.sort((a, b) => a.date.compareTo(b.date));
    final currency = parent.account.currency;
    final byCurrency = <CurrencyInDB, double>{};
    final dates = <DateTime>{};
    var total = 0.0;
    var complete = true;
    var converted = false;
    var estimated = false;

    for (final tx in [parent, ...children]) {
      dates.add(DateUtils.dateOnly(tx.date));
      if (tx.status == TransactionStatus.voided) continue;

      final source = tx.account.currency;
      final value = tx.isTransfer ? -tx.value : tx.value;
      byCurrency[source] = (byCurrency[source] ?? 0) + value;
      estimated |= tx.purchaseReceipt?.estimatedCharge ?? false;
      if (source.code == currency.code) {
        total += value;
        continue;
      }

      final rate = await _rates.findExchangeRate(
        fromCurrency: source.code,
        toCurrency: currency.code,
        date: tx.date,
      );
      if (rate == null) {
        complete = false;
      } else {
        total += value * rate;
        converted = true;
      }
    }

    return TransactionGroup(
      children: children,
      nestedIds: {
        for (final child in children)
          if (nested.contains(child.id)) child.id,
      },
      totals: complete ? {currency: total} : byCurrency,
      estimated: estimated || (complete && converted),
      days: dates.length,
    );
  }
}
