import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/backup_database_service.dart';
import 'package:monekin/core/database/backup/csv_import_service.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/services/csv_import/csv_import_templates.dart';
import 'package:monekin/core/services/csv_import/csv_transaction_parser.dart';

const _usd = CurrencyInDB(
  code: 'USD',
  symbol: r'$',
  name: 'US Dollar',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

const _eur = CurrencyInDB(
  code: 'EUR',
  symbol: '€',
  name: 'Euro',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

void main() {
  late AppDB db;
  late CsvImportService service;
  late CsvImportDefaults defaults;

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    service = CsvImportService.forTesting(
      db,
      categories: CategoryService.forTesting(db),
      tags: TagService.forTesting(db),
      preferredCurrencyCode: () async => 'USD',
    );

    const food = CategoryInDB(
      id: 'food',
      name: 'Food',
      iconId: 'wallet',
      color: '#4385be',
      type: CategoryType.E,
      displayOrder: 0,
    );
    await db.into(db.categories).insert(food);
    await db
        .into(db.tags)
        .insert(
          const TagInDB(
            id: 'tag-1',
            name: 'Trip',
            color: '4385be',
            displayOrder: 0,
          ),
        );

    defaults = CsvImportDefaults(category: Category.fromDB(food, null));
  });

  tearDown(() async {
    await db.close();
  });

  ParsedCsvTransaction expense(int i, {String? account, String? category}) =>
      ParsedCsvTransaction(
        type: TransactionType.expense,
        date: DateTime(2025, 1, 1).add(Duration(minutes: i)),
        amount: 10,
        accountName: account ?? 'Bank',
        categoryName: category,
        tags: i.isEven ? const ['trip'] : const [],
      );

  test(
    'creates each missing account once and links categories and tags',
    () async {
      final count = await service.importTransactions([
        expense(0, category: 'food'),
        expense(1, account: 'bank'),
        expense(2, account: 'Cash', category: 'Unknown'),
      ], defaults);

      expect(count, 3);

      final accounts = await db.select(db.accounts).get();
      expect(accounts.map((e) => e.name).toSet(), {'Bank', 'Cash'});
      expect(accounts.every((e) => e.currencyId == 'USD'), isTrue);

      // The account is as old as its first transaction
      expect(
        accounts.firstWhere((e) => e.name == 'Bank').date,
        DateTime(2025, 1, 1),
      );

      final transactions = await db.select(db.transactions).get();
      expect(transactions.every((e) => e.categoryID == 'food'), isTrue);
      expect(transactions.every((e) => e.value == -10), isTrue);

      // Tags are linked to the transactions that have them
      expect(await db.select(db.transactionTags).get(), hasLength(2));
    },
  );

  test('CSV requires a spending account for savings expenses while preserving transfers', () async {
    await db.into(db.currencies).insert(_usd);
    for (final id in ['Reserve', 'Wallet']) {
      await db
          .into(db.accounts)
          .insert(
            AccountInDB(
              id: id,
              name: id,
              date: DateTime(2024),
              iniValue: 0,
              type: AccountType.money,
              isSaving: id == 'Reserve',
              trackingMode: AccountTrackingMode.transactions,
              iconId: 'wallet',
              displayOrder: 0,
              currencyId: 'USD',
            ),
          );
    }

    final rows = [
      expense(1, account: 'Reserve'),
      ParsedCsvTransaction(
        type: TransactionType.transfer,
        date: DateTime(2025),
        amount: 20,
        accountName: 'Reserve',
        receivingAccountName: 'Wallet',
      ),
    ];
    const ref = (name: 'Reserve', groupName: null);
    final preview = await service.getPreview(rows, defaults);
    expect(preview.requiresAccountMapping, isTrue);
    expect(preview.paymentChoices[ref]!.single.id, 'Wallet');
    await expectLater(
      service.importTransactions(
        rows,
        defaults,
        paymentMappings: const {ref: 'Reserve'},
      ),
      throwsA(isA<CsvAccountMappingRequired>()),
    );
    expect(await db.select(db.transactions).get(), isEmpty);

    expect(
      await service.importTransactions(
        rows,
        defaults,
        paymentMappings: const {ref: 'Wallet'},
      ),
      2,
    );
    final saved = await db.select(db.transactions).get();
    expect(saved.singleWhere((t) => t.type.isTransfer).accountID, 'Reserve');
    expect(saved.singleWhere((t) => !t.type.isTransfer).accountID, 'Wallet');
  });

  Future<AccountInDB> addAccount(
    String name, {
    bool savings = false,
    String currency = 'USD',
    String? group,
    DateTime? opening,
  }) async {
    final account = AccountInDB(
      id: name,
      name: name,
      groupName: group,
      date: opening ?? DateTime(2024),
      iniValue: 0,
      displayOrder: 0,
      type: AccountType.money,
      isSaving: savings,
      trackingMode: AccountTrackingMode.transactions,
      iconId: 'wallet',
      currencyId: currency,
    );
    await db.into(db.accounts).insert(account);
    return account;
  }

  for (final secondSavings in [false, true]) {
    test(
      'ambiguous name and spending account are independent (second savings: $secondSavings)',
      () async {
        await db.into(db.currencies).insert(_usd);
        await addAccount('A.Main', group: 'A', savings: true);
        await addAccount('B.Main', group: 'B', savings: secondSavings);
        await addAccount('Wallet');

        const reference = (name: 'Main', groupName: null);
        const names = {reference: 'A.Main'};
        final payments = {reference: secondSavings ? 'Wallet' : 'B.Main'};
        final rows = [
          expense(1, account: 'Main'),
          ParsedCsvTransaction(
            type: TransactionType.transfer,
            date: DateTime(2025),
            amount: 20,
            accountName: 'Main',
            receivingAccountName: 'Wallet',
          ),
        ];
        final preview = await service.getPreview(
          rows,
          defaults,
          accountMappings: names,
        );
        expect(
          preview.accountChoices[reference]!.map((a) => a.id),
          unorderedEquals(['A.Main', 'B.Main']),
        );
        expect(
          preview.paymentChoices[reference]!.map((a) => a.id),
          contains(payments[reference]),
        );
        expect(preview.sample.single.accountID, 'A.Main');

        await service.importTransactions(
          rows,
          defaults,
          accountMappings: names,
          paymentMappings: payments,
        );
        final saved = await db.select(db.transactions).get();
        expect(saved.singleWhere((t) => t.type.isTransfer).accountID, 'A.Main');
        expect(
          saved.singleWhere((t) => t.type == TransactionType.expense).accountID,
          payments[reference],
        );
      },
    );
  }

  test(
    'CSV currency and earliest payment date constrain preview and commit',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);
      await addAccount('Reserve', savings: true);
      await addAccount('Euros', currency: 'EUR');
      await addAccount('Later', opening: DateTime(2025, 1, 2));
      final eligible = await addAccount('Eligible', opening: DateTime(2025));

      final mapping = CsvImportTemplates.generic.mappingFor([
        'Date',
        'Account',
        'Amount',
        'Currency',
      ]);
      expect(mapping.accountCurrencyColumn, 3);
      final rows = CsvTransactionParser(mapping).parse([
        ['2025-01-03', 'Reserve', '-10', 'USD'],
        ['2025-01-01', 'Reserve', '-100', 'USD'],
      ]).transactions;
      expect(rows, hasLength(2));
      const ref = (name: 'Reserve', groupName: null);
      final preview = await service.getPreview(rows, defaults);
      expect(preview.paymentChoices[ref]!.single.id, eligible.id);

      for (final rejected in ['Euros', 'Later']) {
        await expectLater(
          service.importTransactions(
            rows,
            defaults,
            paymentMappings: {ref: rejected},
          ),
          throwsA(isA<CsvAccountMappingRequired>()),
        );
      }
      final selection = {ref: eligible.id};
      final accepted = await service.getPreview(
        rows,
        defaults,
        paymentMappings: selection,
      );
      expect(
        accepted.sample.map((row) => row.account.currencyId),
        everyElement('USD'),
      );
      await db
          .update(db.accounts)
          .replace(eligible.copyWith(currencyId: 'EUR'));
      await expectLater(
        service.importTransactions(rows, defaults, paymentMappings: selection),
        throwsA(isA<CsvAccountMappingRequired>()),
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );

  test(
    'a default account changed to savings after preview must be remapped',
    () async {
      await db.into(db.currencies).insert(_usd);
      final account = Account(
        id: 'default',
        name: 'Cash',
        iniValue: 0,
        date: DateTime(2024),
        type: AccountType.money,
        displayOrder: 0,
        iconId: 'wallet',
        currency: _usd,
      );
      await db.into(db.accounts).insert(account);
      final options = CsvImportDefaults(
        category: defaults.category,
        account: account,
      );
      final rows = [expense(0)];
      expect((await service.getPreview(rows, options)).total, 1);
      await db.update(db.accounts).replace(account.copyWith(isSaving: true));
      await expectLater(
        service.importTransactions(rows, options),
        throwsA(isA<CsvAccountMappingRequired>()),
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );

  Future<List<ParsedCsvTransaction>> parseFile(
    String format,
    String csv,
  ) async {
    final table = await BackupDatabaseService().processCsv(csv);
    final template = CsvImportTemplates.apps.firstWhere(
      (t) => t.matches(table.first),
      orElse: () => CsvImportTemplates.generic,
    );
    expect(template.id, format);
    return CsvTransactionParser(template.mappingFor(table.first))
        .parse(table.skip(1).toList())
        .transactions;
  }

  for (final (format, csv) in [
    (
      'spendee',
      'date,wallet,type,category name,amount,currency\n2026-12-01,Reserve,Expense,Food,100,USD',
    ),
    (
      'wallet',
      'account,category,currency,amount,ref_currency_amount,type,date\nReserve,Food,USD,100,95,Expense,2026-12-01',
    ),
    (
      'cashew',
      'account,amount,currency,date,category name\nReserve,-100,USD,2026-12-01,Food',
    ),
  ]) {
    test(
      '$format keeps the payment currency through mapping and import',
      () async {
        await db.into(db.currencies).insert(_usd);
        await db.into(db.currencies).insert(_eur);
        await addAccount('Reserve', currency: 'EUR', savings: true);
        await addAccount('Euros', currency: 'EUR');
        await addAccount('Dollars');
        final rows = await parseFile(format, csv);
        expect(rows.single.accountCurrency, 'USD');

        const source = (name: 'Reserve', groupName: null);
        final preview = await service.getPreview(rows, defaults);
        expect(preview.paymentChoices[source]!.single.id, 'Dollars');
        await service.importTransactions(
          rows,
          defaults,
          paymentMappings: const {source: 'Dollars'},
        );
        final saved = await db.select(db.transactions).getSingle();
        expect((saved.accountID, saved.value), ('Dollars', -100));
      },
    );
  }

  test(
    'both transfer legs need matching currency and dates, including at commit',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);
      await addAccount('Source', opening: DateTime(2027));
      await addAccount('Target');
      final savings = await addAccount('Reserve', savings: true);
      final euros = await addAccount('Euros', currency: 'EUR');
      await addAccount('Too late', currency: 'EUR', opening: DateTime(2027));
      final rows = await parseFile(
        'generic',
        'ID,Amount,Date,Account,Currency,Category,Subcategory\n'
            'move,-100,2026-12-01,Source,USD,TRANSFER,\n'
            'move,90,2026-12-01,Target,EUR,TRANSFER,\n'
            'spend,-5,2026-12-02,Source,USD,Food,',
      );
      const source = (name: 'Source', groupName: null);
      const target = (name: 'Target', groupName: null);
      final preview = await service.getPreview(rows, defaults);
      expect(preview.requiresAccountMapping, isTrue);
      expect(
        preview.accountChoices[source]!.map((a) => a.id),
        unorderedEquals(['Reserve', 'Target']),
      );
      expect(preview.accountChoices[target]!.single.id, 'Euros');
      await expectLater(
        service.importTransactions(rows, defaults),
        throwsA(isA<CsvAccountMappingRequired>()),
      );

      final mapping = {source: savings.id, target: euros.id};
      const payments = {source: 'Target'};
      final ready = await service.getPreview(
        rows,
        defaults,
        accountMappings: mapping,
        paymentMappings: payments,
      );
      expect(ready.requiresAccountMapping, isFalse);
      final transfer = ready.sample.singleWhere((t) => t.type.isTransfer);
      expect(
        (transfer.account.currencyId, transfer.receivingAccount!.currencyId),
        ('USD', 'EUR'),
      );

      Future<int> commit() => service.importTransactions(
        rows,
        defaults,
        accountMappings: mapping,
        paymentMappings: payments,
      );
      for (final stale in [
        savings.copyWith(currencyId: 'EUR'),
        euros.copyWith(date: DateTime(2027)),
      ]) {
        await db.update(db.accounts).replace(stale);
        await expectLater(commit(), throwsA(isA<CsvAccountMappingRequired>()));
        expect(await db.select(db.transactions).get(), isEmpty);
        await db
            .update(db.accounts)
            .replace(stale.id == savings.id ? savings : euros);
      }

      expect(await commit(), 2);
      final saved = await db.select(db.transactions).get();
      final move = saved.singleWhere((t) => t.type.isTransfer);
      expect(
        (
          move.accountID,
          move.value,
          move.receivingAccountID,
          move.valueInDestiny,
        ),
        ('Reserve', 100, 'Euros', 90),
      );
      expect(
        saved.singleWhere((t) => t.type.isIncomeOrExpense).accountID,
        'Target',
      );
    },
  );

  test(
    'equal amounts in different currencies retain the explicit CSV credit',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);
      await addAccount('Dollars');
      await addAccount('Euros', currency: 'EUR');
      final rows = await parseFile(
        'generic',
        'ID,Amount,Date,Account,Currency,Category,Subcategory\n'
            'move,-100,2026-12-01,Dollars,USD,TRANSFER,\n'
            'move,100,2026-12-01,Euros,EUR,TRANSFER,',
      );
      expect(rows.single.valueInDestiny, 100);
      final preview = await service.getPreview(rows, defaults);
      expect(preview.sample.single.valueInDestiny, 100);

      await service.importTransactions(rows, defaults);
      final transfer = await db.select(db.transactions).getSingle();
      expect((transfer.value, transfer.valueInDestiny), (100, 100));
    },
  );

  for (final currencyColumn in [true, false]) {
    test(
      'an absent credit blocks the whole cross-currency file (currency column: $currencyColumn)',
      () async {
        await db.into(db.currencies).insert(_usd);
        await db.into(db.currencies).insert(_eur);
        await addAccount('Dollars');
        await addAccount('Euros', currency: 'EUR');
        final currency = currencyColumn ? ',USD' : '';
        final rows = await parseFile(
          'generic',
          'Amount,Date,Account${currencyColumn ? ',Currency' : ''},To Account\n'
              '-12,2026-12-01,Spending$currency,\n'
              '-100,2026-12-01,Dollars$currency,Euros',
        );
        expect(rows, hasLength(2));
        final preview = await service.getPreview(rows, defaults);
        expect(preview.missingTransferCredits, 1);
        expect(preview.canImport, isFalse);
        expect(preview.sample.single.value, -12);
        await expectLater(
          service.importTransactions(rows, defaults),
          throwsA(isA<CsvMissingTransferCredit>()),
        );
        expect(await db.select(db.transactions).get(), isEmpty);
        expect(await db.select(db.accounts).get(), hasLength(2));
      },
    );
  }

  test(
    'a one-row same-currency transfer is rechecked when importing',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);
      await addAccount('Dollars');
      final bank = await addAccount('Bank');
      final rows = await parseFile(
        'generic',
        'Amount,Date,Account,Currency,To Account\n-100,2026-12-01,Dollars,USD,Bank',
      );
      expect((await service.getPreview(rows, defaults)).canImport, isTrue);
      await db.update(db.accounts).replace(bank.copyWith(currencyId: 'EUR'));
      await expectLater(
        service.importTransactions(rows, defaults),
        throwsA(isA<CsvMissingTransferCredit>()),
      );

      await db.update(db.accounts).replace(bank);
      expect(await service.importTransactions(rows, defaults), 1);
      final transfer = await db.select(db.transactions).getSingle();
      expect(
        (transfer.value, transfer.receivingAccountID, transfer.valueInDestiny),
        (100, bank.id, null),
      );
    },
  );

  test(
    'the generic CSV correction pairs signed Transfer rows without To Account',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);
      await addAccount('Dollars');
      await addAccount('Euros', currency: 'EUR');
      final rows = await parseFile(
        'generic',
        'Amount,Date,Account,Currency,Type\n'
            '-100,2026-12-01,Dollars,USD,Transfer\n'
            '90,2026-12-01,Euros,EUR,Transfer',
      );
      expect(rows.single.type, TransactionType.transfer);
      final preview = await service.getPreview(rows, defaults);
      expect(preview.canImport, isTrue);
      expect(preview.missingTransferCredits, 0);
      expect(await service.importTransactions(rows, defaults), 1);
      final move = await db.select(db.transactions).getSingle();
      expect(
        (
          move.accountID,
          move.value,
          move.receivingAccountID,
          move.valueInDestiny,
        ),
        ('Dollars', 100, 'Euros', 90),
      );
    },
  );

  test('imports a transfer as a single transaction without category', () async {
    await service.importTransactions([
      ParsedCsvTransaction(
        type: TransactionType.transfer,
        date: DateTime(2025, 1, 1),
        amount: 25,
        accountName: 'Bank',
        receivingAccountName: 'Cash',
        valueInDestiny: 24,
      ),
    ], defaults);

    final transfer = (await db.select(db.transactions).get()).single;
    final accounts = {
      for (final a in await db.select(db.accounts).get()) a.name: a.id,
    };

    expect(transfer.categoryID, isNull);
    expect(transfer.accountID, accounts['Bank']);
    expect(transfer.receivingAccountID, accounts['Cash']);
    expect(transfer.value, 25);
    expect(transfer.valueInDestiny, 24);
  });

  test('the mapped accounts identify a cross-currency pair without currency columns', () async {
    await db.into(db.currencies).insert(_usd);
    await db.into(db.currencies).insert(_eur);
    await addAccount('Dollars');
    await addAccount('Euros', currency: 'EUR');
    final rows = await parseFile(
      'cashew',
      'account,amount,date,category name,note\n'
          'Dollars,-100,2026-12-01,Transfer,Dollars → Euros\n'
          'Euros,100,2026-12-01,Transfer,Dollars → Euros',
    );
    expect(rows.single.type, TransactionType.transfer);
    await service.importTransactions(rows, defaults);
    expect((await db.select(db.transactions).getSingle()).valueInDestiny, 100);
  });

  test(
    'imports full grouped names and the currencies of new accounts',
    () async {
      await db.into(db.currencies).insert(_usd);
      await db.into(db.currencies).insert(_eur);

      final transfer = ParsedCsvTransaction(
        type: TransactionType.transfer,
        date: DateTime(2025, 1, 1),
        amount: 25,
        accountName: 'Bank.A.Main',
        accountGroupName: 'Bank.A',
        accountCurrency: 'EUR',
        receivingAccountName: 'Bank B.Main',
        receivingAccountGroupName: 'Bank B',
        receivingAccountCurrency: 'USD',
        valueInDestiny: 24,
      );

      expect(await service.importTransactions([transfer], defaults), 1);
      expect(await service.importTransactions([transfer], defaults), 1);

      final accounts = {
        for (final a in await db.select(db.accounts).get()) a.name: a,
      };
      expect(accounts, hasLength(2));
      expect(accounts['Bank.A.Main']!.groupName, 'Bank.A');
      expect(accounts['Bank.A.Main']!.currencyId, 'EUR');
      expect(accounts['Bank B.Main']!.groupName, 'Bank B');
      expect(accounts['Bank B.Main']!.currencyId, 'USD');

      for (final operation in await db.select(db.transactions).get()) {
        expect(operation.accountID, accounts['Bank.A.Main']!.id);
        expect(operation.receivingAccountID, accounts['Bank B.Main']!.id);
        expect(operation.valueInDestiny, 24);
      }
    },
  );

  test(
    'requires an explicit mapping for ambiguous legacy short names',
    () async {
      await db.into(db.currencies).insert(_usd);

      for (final (id, name, groupName) in [
        ('legacy', 'Main', 'Bank A'),
        ('grouped', 'Bank B.Main', 'Bank B'),
      ]) {
        await db
            .into(db.accounts)
            .insert(
              AccountInDB(
                id: id,
                name: name,
                groupName: groupName,
                displayOrder: 0,
                iniValue: 0,
                date: DateTime(2024),
                type: AccountType.money,
                isSaving: false,
                trackingMode: AccountTrackingMode.transactions,
                iconId: 'wallet',
                currencyId: 'USD',
              ),
            );
      }

      final rows = [
        expense(0, account: 'Main'),
        expense(1, account: 'Bank A.Main'),
      ];
      const reference = (name: 'Main', groupName: null);
      final preview = await service.getPreview(rows, defaults);
      expect(preview.requiresAccountMapping, isTrue);
      expect(
        preview.accountChoices[reference]!.map((a) => a.id),
        unorderedEquals(['legacy', 'grouped']),
      );
      await expectLater(
        service.importTransactions(rows, defaults),
        throwsA(isA<CsvAccountMappingRequired>()),
      );
      expect(await db.select(db.transactions).get(), isEmpty);

      expect(
        await service.importTransactions(
          rows,
          defaults,
          accountMappings: const {reference: 'grouped'},
        ),
        2,
      );
      final transactions = (await db.select(db.transactions).get())
        ..sort((a, b) => a.date.compareTo(b.date));
      expect(transactions.map((tr) => tr.accountID), ['grouped', 'legacy']);
    },
  );

  test(
    'imports nothing for a transfer that the default account empties',
    () async {
      final account = Account.fromDB(
        AccountInDB(
          id: 'default',
          name: 'Default',
          iniValue: 0,
          displayOrder: 0,
          date: DateTime(2020),
          type: AccountType.money,
          isSaving: false,
          trackingMode: AccountTrackingMode.transactions,
          iconId: 'wallet',
          currencyId: 'USD',
        ),
        const CurrencyInDB(
          code: 'USD',
          symbol: r'$',
          name: 'US Dollar',
          decimalPlaces: 2,
          isDefault: true,
          type: 0,
        ),
      );

      final count = await service.importTransactions([
        ParsedCsvTransaction(
          type: TransactionType.transfer,
          date: DateTime(2025, 1, 1),
          amount: 25,
          accountName: 'Bank',
          receivingAccountName: 'Cash',
        ),
      ], CsvImportDefaults(category: defaults.category, account: account));

      expect(count, 0);
    },
  );

  test('imports a very large file in a reasonable time', () async {
    const total = 20000;
    final stopwatch = Stopwatch()..start();

    final count = await service.importTransactions([
      for (var i = 0; i < total; i++)
        expense(i, account: 'Account ${i % 5}', category: 'Food'),
    ], defaults);

    stopwatch.stop();

    expect(count, total);
    expect(await db.select(db.transactions).get(), hasLength(total));
    expect(await db.select(db.accounts).get(), hasLength(5));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 20)));
  });
}
