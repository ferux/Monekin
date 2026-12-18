import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_migrations.dart';

void main() {
  test(
    'applies new Ferux versions without changing the Monekin version',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ferux-migration-',
      );
      addTearDown(() => directory.delete(recursive: true));

      final file = File('${directory.path}/test.db');
      var db = AppDB.forTesting(NativeDatabase(file));

      try {
        final upstreamVersion = await db
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle();
        expect(upstreamVersion, db.schemaVersion);
        expect(await _appliedVersions(db), [1, 2, 3, 4]);

        await migrateFerux(
          db,
          latestVersion: 5,
          loadMigration: (version) async {
            expect(version, 5);
            return 'CREATE TABLE ferux_test (id INTEGER PRIMARY KEY);';
          },
        );
        expect(await _appliedVersions(db), [1, 2, 3, 4, 5]);
        expect(
          await db
              .customSelect('PRAGMA user_version')
              .map((row) => row.read<int>('user_version'))
              .getSingle(),
          upstreamVersion,
        );
      } finally {
        await db.close();
      }

      db = AppDB.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      await expectLater(_appliedVersions(db), throwsStateError);
    },
  );

  test('a failed migration rolls back its schema and ledger entry', () async {
    final db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await expectLater(
      migrateFerux(
        db,
        latestVersion: 5,
        loadMigration: (_) async => '''
          CREATE TABLE ferux_test (id INTEGER PRIMARY KEY);
          INSERT INTO ferux_missing_table VALUES (1);
        ''',
      ),
      throwsException,
    );

    expect(await _appliedVersions(db), [1, 2, 3, 4]);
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

    expect(await _appliedVersions(db), [1, 2, 3, 4]);
    await migrateFerux(
      db,
      loadMigration: (_) async => throw StateError('Unexpected migration'),
    );

    expect(await _appliedVersions(db), [1, 2, 3, 4]);
  });
}

Future<List<int>> _appliedVersions(AppDB db) => db
    .customSelect('SELECT version FROM ferux_migrations ORDER BY version')
    .map((row) => row.read<int>('version'))
    .get();
