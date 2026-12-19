import 'package:csv/csv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/backup_database_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/services/csv_import/csv_import_templates.dart';
import 'package:monekin/core/services/csv_import/csv_transaction_parser.dart';

const _eur = CurrencyInDB(
  code: 'EUR',
  symbol: '€',
  name: 'Euro',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

const _usd = CurrencyInDB(
  code: 'USD',
  symbol: r'$',
  name: 'US Dollar',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

AccountInDB _account(String id, String currencyId, {String? groupName}) =>
    AccountInDB(
      id: id,
      name: id,
      groupName: groupName,
      iniValue: 0,
      date: DateTime(2026),
      type: AccountType.money,
      isSaving: false,
      trackingMode: AccountTrackingMode.transactions,
      iconId: 'wallet',
      displayOrder: 0,
      currencyId: currencyId,
    );

const _tag = TagInDB(id: 'tag', name: 'Trip', color: 'FF0000', displayOrder: 0);

List<List<dynamic>> _export(List<MoneyTransaction> transactions) => Csv()
    .decode(BackupDatabaseService().createCsvFromTransactions(transactions));

void main() {
  test('exports one aligned row per account of a transfer', () {
    final transfer = MoneyTransaction(
      id: 'transfer',
      date: DateTime(2026, 5, 15),
      value: 100,
      valueInDestiny: 110,
      isHidden: false,
      type: TransactionType.transfer,
      account: _account('Bank', 'EUR'),
      accountCurrency: _eur,
      receivingAccount: _account('Savings', 'USD'),
      receivingAccountCurrency: _usd,
      currentValueInPreferredCurrency: 100,
      tags: const [_tag],
    );

    final rows = _export([transfer]);
    final header = rows.first;

    expect(rows, hasLength(3));
    for (final row in rows) {
      expect(row, hasLength(header.length));
    }
    expect(rows[1].sublist(1, 2), ['-100.00']);
    expect(rows[1].sublist(5), ['Bank', 'EUR', 'TRANSFER', '', 'Trip']);
    expect(rows[2].sublist(1, 2), ['110.00']);
    expect(rows[2].sublist(5), ['Savings', 'USD', 'TRANSFER', '', 'Trip']);
  });

  test('exports category and subcategory in their own columns', () {
    final expense = MoneyTransaction(
      id: 'expense',
      date: DateTime(2026, 5, 15),
      value: -25,
      isHidden: false,
      type: TransactionType.expense,
      account: _account('Bank', 'EUR'),
      accountCurrency: _eur,
      category: const CategoryInDB(
        id: 'sub',
        name: 'Restaurants',
        iconId: 'food',
        displayOrder: 0,
        parentCategoryID: 'parent',
      ),
      parentCategory: const CategoryInDB(
        id: 'parent',
        name: 'Food',
        iconId: 'food',
        displayOrder: 0,
      ),
      currentValueInPreferredCurrency: -25,
      tags: const [],
    );

    final rows = _export([expense]);

    expect(rows, hasLength(2));
    expect(rows[1].sublist(5), ['Bank', 'EUR', 'Food', 'Restaurants', '']);
  });

  test('round-trips both grouped transfer legs and their currencies', () {
    final transfers = [
      for (final (id, origin, destination) in [
        ('first', 'Bank.A', 'Bank B'),
        ('second', 'Bank B', 'Bank.A'),
      ])
        MoneyTransaction(
          id: id,
          date: DateTime(2026, 5, 15),
          value: 100,
          valueInDestiny: 110,
          isHidden: false,
          type: TransactionType.transfer,
          account: _account('$origin.Main', 'EUR', groupName: origin),
          accountCurrency: _eur,
          receivingAccount: _account(
            '$destination.Main',
            'USD',
            groupName: destination,
          ),
          receivingAccountCurrency: _usd,
          currentValueInPreferredCurrency: 100,
          tags: const [],
        ),
    ];
    final rows = _export(transfers)
        .map((row) => row.map((cell) => cell.toString()).toList())
        .toList();

    expect(rows.first.last, 'Account group');
    expect(rows[1][5], 'Bank.A.Main');
    expect(rows[2][5], 'Bank B.Main');

    // Both transfers have the same timestamp, even when CSV rows are reordered.
    final mapping = CsvImportTemplates.generic.mappingFor(rows.first);
    final parsed = CsvTransactionParser(mapping)
        .parse([rows[1], rows[3], rows[4], rows[2]]);

    expect(parsed.unpairedTransfers, 0);
    expect(parsed.transactions, hasLength(2));
    final first = parsed.transactions.first;
    expect(first.type, TransactionType.transfer);
    expect(first.accountName, 'Bank.A.Main');
    expect(first.accountGroupName, 'Bank.A');
    expect(first.accountCurrency, 'EUR');
    expect(first.receivingAccountName, 'Bank B.Main');
    expect(first.receivingAccountGroupName, 'Bank B');
    expect(first.receivingAccountCurrency, 'USD');
    expect(first.valueInDestiny, 110);
  });
}
