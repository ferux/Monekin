import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/backup_database_service.dart';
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
          hasLength(3),
        );
      },
    );
  }

  test('round trips a snapshot and drops orphaned extensions', () async {
    final account = (await database.select(database.accounts).get()).first;
    final expense = await database
        .customSelect("SELECT id FROM transactions WHERE type = 'E' LIMIT 1")
        .getSingle();
    final expenseId = expense.read<String>('id');
    await database.customStatement(
      "INSERT INTO ferux_transactions VALUES (?, 'EUR', 20, 1)",
      [expenseId],
    );
    await database.customStatement(
      "INSERT INTO ferux_settings SELECT 'vacationTagId', id FROM tags LIMIT 1",
    );
    final tag = await database.customSelect('SELECT value FROM ferux_settings').getSingle();

    await database.customStatement(
      'INSERT INTO ferux_accounts VALUES (?, ?, ?)',
      [account.id, '0042', 0],
    );
    await database.customStatement(
      "INSERT INTO ferux_accounts VALUES ('missing-account', '1234', 1)",
    );
    final snapshot = File('${directory.path}/snapshot.db');
    await snapshot.writeAsBytes(await backup.getDbFileInBytes());
    await database.customStatement('DELETE FROM ferux_accounts');
    await database.customStatement('DELETE FROM ferux_transactions');
    await database.customStatement('DELETE FROM ferux_settings');

    await backup.restoreDatabaseFile(snapshot);

    final savedOptions = await database
        .customSelect('SELECT * FROM ferux_accounts')
        .getSingle();
    expect(savedOptions.read<String>('account_id'), account.id);
    expect(savedOptions.read<String>('card_last_four'), '0042');
    expect(savedOptions.read<int>('include_in_available'), 0);

    final restored = await database.customSelect('SELECT * FROM ferux_transactions').getSingle();
    expect(restored.read<String>('transaction_id'), expenseId);
    expect(restored.read<double>('original_amount'), 20);
    expect(restored.read<int>('estimated'), 1);
    final activeTag = await database.customSelect('SELECT value FROM ferux_settings').getSingle();
    expect(activeTag.read<String>('value'), tag.read<String>('value'));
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
      hasLength(3),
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
