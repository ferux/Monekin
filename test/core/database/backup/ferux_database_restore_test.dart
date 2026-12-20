import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/backup_database_service.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late AppDB database;
  late BackupDatabaseService backup;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ferux-restore-');
    addTearDown(() => directory.delete(recursive: true));

    final destination = await _sample(14).copy('${directory.path}/live.db');
    database = AppDB.forImport(destination);
    addTearDown(database.close);
    backup = BackupDatabaseService()..db = database;

    await database.validateImport();
  });

  for (final version in [13, 14]) {
    test(
      'restores a Monekin v$version backup and preserves ledger IDs',
      () async {
        final source = _sample(version);
        final sourceDatabase = sqlite3.open(
          source.path,
          mode: OpenMode.readOnly,
        );
        addTearDown(sourceDatabase.close);
        final sourceAccounts = _ids(sourceDatabase, 'accounts');
        final sourceTransactions = _ids(sourceDatabase, 'transactions');

        await backup.restoreDatabaseFile(source);

        expect(
          (await database.select(database.accounts).get()).map((row) => row.id),
          unorderedEquals(sourceAccounts),
        );
        expect(
          (await database.select(database.transactions).get()).map(
            (row) => row.id,
          ),
          unorderedEquals(sourceTransactions),
        );
        expect(
          await database.customSelect('SELECT * FROM ferux_migrations').get(),
          hasLength(5),
        );
      },
    );
  }

  test(
    'restores a Ferux v3 backup and keeps old cards and tag settings',
    () async {
      final source = await _sample(14).copy('${directory.path}/ferux-v3.db');
      final rawSource = sqlite3.open(source.path);
      late final String accountId;
      late final String tagId;
      try {
        rawSource.execute(
          'CREATE TABLE ferux_migrations(version INTEGER PRIMARY KEY)',
        );
        for (final version in [1, 2, 3]) {
          rawSource.execute(
            File('assets/sql/ferux/migrations/v$version.sql')
                .readAsStringSync(),
          );
          rawSource.execute('INSERT INTO ferux_migrations VALUES (?)', [
            version,
          ]);
        }
        accountId =
            rawSource.select('SELECT id FROM accounts LIMIT 1').single['id']
                as String;
        tagId =
            rawSource.select('SELECT id FROM tags LIMIT 1').single['id']
                as String;
        rawSource.execute('INSERT INTO ferux_accounts VALUES (?, ?, ?)', [
          accountId,
          '0042',
          0,
        ]);
        rawSource.execute(
          "INSERT INTO ferux_settings VALUES ('vacationTagId', ?)",
          [tagId],
        );
      } finally {
        rawSource.close();
      }

      await backup.restoreDatabaseFile(source);

      final card = await database
          .customSelect('SELECT * FROM ferux_accounts')
          .getSingle();
      expect(card.read<String>('account_id'), accountId);
      expect(card.read<String>('card_last_four'), '0042');
      expect(card.read<int>('is_card'), 1);
      expect(card.read<int>('include_in_available'), 0);
      final restoredMode = await TagService.forTesting(database)
          .watchVacationMode()
          .first;
      expect(restoredMode.tag?.id, tagId);
      expect(restoredMode.isEnabled, isTrue);
      expect(
        await database.customSelect('SELECT * FROM ferux_vacations').get(),
        isEmpty,
      );
    },
  );

  test('round trips a snapshot and drops orphaned extensions', () async {
    final account = (await database.select(database.accounts).get()).firstWhere(
      (account) => account.type == AccountType.money,
    );
    final expense = await database
        .customSelect("SELECT id FROM transactions WHERE type = 'E' LIMIT 1")
        .getSingle();
    final expenseId = expense.read<String>('id');
    await database.customStatement(
      "INSERT INTO ferux_transactions VALUES (?, 'EUR', 20, 1)",
      [expenseId],
    );
    await database.customStatement(
      "INSERT INTO ferux_settings SELECT 'rememberedVacationTagId', id FROM tags LIMIT 1",
    );
    final tag = await database
        .customSelect('SELECT value FROM ferux_settings')
        .getSingle();
    await database.customStatement(
      "INSERT INTO ferux_settings VALUES ('vacationTagId', 'missing-tag')",
    );

    await database.customStatement(
      'INSERT INTO ferux_accounts '
      '(account_id, card_last_four, include_in_available, is_card) VALUES (?, ?, ?, ?)',
      [account.id, '0042', 0, 1],
    );
    await database.customStatement(
      "INSERT INTO ferux_accounts VALUES ('missing-account', '1234', 1, 1)",
    );
    await database.customStatement(
      '''
      INSERT INTO ferux_card_aliases VALUES
        (?, 1, '0123'), (?, 0, '0007'), ('missing-account', 0, '9999')
      ''',
      [account.id, account.id],
    );
    await database.customStatement(
      "INSERT INTO ferux_vacations VALUES (?, '2026-04-04', '2026-04-06')",
      [tag.read<String>('value')],
    );
    await database.customStatement(
      "INSERT INTO ferux_vacations VALUES ('missing-tag', '2026-05-04', '2026-05-06')",
    );
    final snapshot = File('${directory.path}/snapshot.db');
    await snapshot.writeAsBytes(await backup.getDbFileInBytes());
    await database.customStatement('DELETE FROM ferux_accounts');
    await database.customStatement('DELETE FROM ferux_transactions');
    await database.customStatement('DELETE FROM ferux_settings');
    await database.customStatement('DELETE FROM ferux_vacations');

    await backup.restoreDatabaseFile(snapshot);

    final savedOptions = await database
        .customSelect('SELECT * FROM ferux_accounts')
        .getSingle();
    expect(savedOptions.read<String>('account_id'), account.id);
    expect(savedOptions.readNullable<String>('card_last_four'), '0042');
    expect(savedOptions.read<int>('include_in_available'), 0);
    expect(savedOptions.read<int>('is_card'), 1);
    final restoredCard = await AccountService.forTesting(database)
        .getAccountById(account.id)
        .first;
    expect(restoredCard?.cardLastFour, '0042');
    expect(restoredCard?.cardAliases, ['0007', '0123']);
    expect(
      await database
          .customSelect('SELECT card_last_four FROM ferux_card_aliases')
          .get(),
      hasLength(2),
    );

    final trip = await database
        .customSelect('SELECT * FROM ferux_vacations')
        .getSingle();
    expect(trip.read<String>('tag_id'), tag.read<String>('value'));
    expect(trip.read<String>('start_date'), '2026-04-04');
    expect(trip.read<String>('end_date'), '2026-04-06');

    final restored = await database
        .customSelect('SELECT * FROM ferux_transactions')
        .getSingle();
    expect(restored.read<String>('transaction_id'), expenseId);
    expect(restored.read<double>('original_amount'), 20);
    expect(restored.read<int>('estimated'), 1);
    final validSetting = await database
        .customSelect('SELECT key FROM ferux_settings')
        .getSingle();
    expect(validSetting.read<String>('key'), 'rememberedVacationTagId');
    final restoredMode = await TagService.forTesting(database)
        .watchVacationMode()
        .first;
    expect(restoredMode.tag?.id, tag.read<String>('value'));
    expect(restoredMode.isEnabled, isFalse);
  });

  test('rejects a future Ferux version and keeps the open database', () async {
    final source = await _sample(13).copy('${directory.path}/future.db');
    final rawSource = sqlite3.open(source.path);
    rawSource.execute('''
      CREATE TABLE ferux_migrations(version INTEGER PRIMARY KEY);
      INSERT INTO ferux_migrations VALUES (99);
    ''');
    rawSource.close();
    final original = await database.select(database.transactions).get();

    await expectLater(backup.restoreDatabaseFile(source), throwsStateError);

    expect(await database.select(database.transactions).get(), original);
    expect(
      await database.customSelect('SELECT * FROM ferux_migrations').get(),
      hasLength(5),
    );
  });

  test('rejects a future SQLite schema version', () async {
    final source = await _sample(14).copy('${directory.path}/future.db');
    final rawSource = sqlite3.open(source.path);
    rawSource.execute('PRAGMA user_version = 99');
    rawSource.close();
    final original = await database.select(database.accounts).get();

    await expectLater(backup.restoreDatabaseFile(source), throwsStateError);

    expect(await database.select(database.accounts).get(), original);
  });

  test('a failed upstream migration keeps the open database', () async {
    final source = await _sample(13).copy('${directory.path}/broken.db');
    final rawSource = sqlite3.open(source.path);
    rawSource.execute('ALTER TABLE accountSnapshots ADD COLUMN cash REAL');
    rawSource.close();
    final original = await database.select(database.accounts).get();

    await expectLater(
      backup.restoreDatabaseFile(source),
      throwsA(isA<MigrationFailedException>()),
    );

    expect(await database.select(database.accounts).get(), original);
  });
}

File _sample(int version) => File('assets/sql/samples/v${version}_sample.db');

List<String> _ids(Database database, String table) => [
  for (final row in database.select('SELECT id FROM $table'))
    row['id'] as String,
];
