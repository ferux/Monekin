import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_migrations.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'v7 reconstructs currency codes for v6 prices and marks their origin',
    () {
      final old = sqlite3.openInMemory();
      addTearDown(old.close);
      old.execute('''
      CREATE TABLE accounts(id TEXT PRIMARY KEY, currencyId TEXT);
      CREATE TABLE securities(id TEXT PRIMARY KEY, currencyId TEXT);
      CREATE TABLE accountSnapshots(id TEXT PRIMARY KEY, accountID TEXT);
      CREATE TABLE holdingSnapshots(snapshotID TEXT, securityID TEXT);
      INSERT INTO accounts VALUES ('broker', 'USD');
      INSERT INTO securities VALUES ('ABC', 'EUR');
      INSERT INTO accountSnapshots VALUES ('saved', 'broker');
      INSERT INTO holdingSnapshots VALUES ('saved', 'ABC');
    ''');
      old.execute(File(feruxMigrationPath(6)).readAsStringSync());
      old.execute('''
      INSERT INTO ferux_snapshot_prices VALUES ('saved','ABC',10,1.1);
      INSERT INTO ferux_snapshot_prices VALUES ('gone','deleted',7,1);
    ''');
      old.execute(File(feruxMigrationPath(7)).readAsStringSync());

      final saved = old.select('SELECT * FROM ferux_snapshot_prices').single;
      expect(saved['security_currency'], 'EUR');
      expect(saved['account_currency'], 'USD');
      expect(saved['currencies_inferred'], 1);
      expect(saved['price'], 10);
      expect(saved['rate'], 1.1);
    },
  );

  test(
    'upgrades a Ferux v4 card without changing the Monekin version',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ferux-migration-',
      );
      addTearDown(() => directory.delete(recursive: true));

      final file = await File('assets/sql/samples/v14_sample.db')
          .copy('${directory.path}/test.db');
      final raw = sqlite3.open(file.path);
      late final String accountId;
      const upstreamVersion = 14;
      try {
        raw.execute('PRAGMA user_version = $upstreamVersion');
        raw.execute(
          'CREATE TABLE ferux_migrations (version INTEGER PRIMARY KEY)',
        );
        for (final version in [1, 2, 3, 4]) {
          raw.execute(File(feruxMigrationPath(version)).readAsStringSync());
          raw.execute('INSERT INTO ferux_migrations VALUES (?)', [version]);
        }
        accountId =
            raw
                    .select(
                      "SELECT id FROM accounts WHERE type = 'money' LIMIT 1",
                    )
                    .single['id']
                as String;
        raw.execute(
          'INSERT INTO ferux_accounts (account_id, card_last_four, is_card, include_in_available) VALUES (?, ?, ?, ?)',
          [accountId, '0042', 1, 0],
        );
      } finally {
        raw.close();
      }

      final db = AppDB.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      expect(await _appliedVersions(db), [1, 2, 3, 4, 5, 6, 7]);
      expect(
        await db
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        upstreamVersion,
      );
      final card = await db
          .customSelect('SELECT * FROM ferux_accounts')
          .getSingle();
      expect(card.read<String>('account_id'), accountId);
      expect(card.read<String>('card_last_four'), '0042');
      expect(card.read<int>('is_card'), 1);
      expect(card.read<int>('include_in_available'), 0);
      expect(
        await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
        isEmpty,
      );
    },
  );

  test('a failed migration rolls back its schema and ledger entry', () async {
    final db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await expectLater(
      migrateFerux(
        db,
        latestVersion: 8,
        loadMigration: (_) async => '''
          CREATE TABLE ferux_test (id INTEGER PRIMARY KEY);
          INSERT INTO ferux_missing_table VALUES (1);
        ''',
      ),
      throwsException,
    );

    expect(await _appliedVersions(db), [1, 2, 3, 4, 5, 6, 7]);
    expect(
      await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE name = 'ferux_test'",
          )
          .get(),
      isEmpty,
    );
  });

  test('reopens the same Ferux version without rerunning migrations', () async {
    final db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    expect(await _appliedVersions(db), [1, 2, 3, 4, 5, 6, 7]);
    await migrateFerux(
      db,
      loadMigration: (_) async => throw StateError('Unexpected migration'),
    );

    expect(await _appliedVersions(db), [1, 2, 3, 4, 5, 6, 7]);
  });

  test('refuses to open a database with a future Ferux version', () async {
    final directory = await Directory.systemTemp.createTemp('ferux-future-');
    addTearDown(() => directory.delete(recursive: true));

    final file = File('${directory.path}/future.db');
    final db = AppDB.forTesting(NativeDatabase(file));
    try {
      await db.customStatement('INSERT INTO ferux_migrations VALUES (8)');
    } finally {
      await db.close();
    }

    final reopened = AppDB.forTesting(NativeDatabase(file));
    addTearDown(reopened.close);
    await expectLater(_appliedVersions(reopened), throwsStateError);
  });
}

Future<List<int>> _appliedVersions(AppDB db) => db
    .customSelect('SELECT version FROM ferux_migrations ORDER BY version')
    .map((row) => row.read<int>('version'))
    .get();
