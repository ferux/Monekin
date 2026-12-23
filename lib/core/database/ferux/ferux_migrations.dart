import 'package:drift/drift.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:monekin/core/database/app_db.dart';

const _latestFeruxVersion = 6;

String feruxMigrationPath(int version) =>
    'assets/sql/ferux/migrations/v$version.sql';

Future<void> migrateFerux(
  AppDB db, {
  Future<String> Function(int)? loadMigration,
  int latestVersion = _latestFeruxVersion,
}) async {
  final loadSql =
      loadMigration ??
      (version) => rootBundle.loadString(feruxMigrationPath(version));

  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS ferux_migrations (
      version INTEGER PRIMARY KEY CHECK (version > 0)
    )
  ''');

  final appliedMigrations = await db
      .customSelect('SELECT version FROM ferux_migrations ORDER BY version')
      .map((row) => row.read<int>('version'))
      .get();

  if (appliedMigrations.isNotEmpty && appliedMigrations.last > latestVersion) {
    throw StateError('The database requires a newer Ferux version.');
  }

  for (final (index, version) in appliedMigrations.indexed) {
    if (version != index + 1) {
      throw StateError('The Ferux migration history is incomplete.');
    }
  }

  for (
    var version = appliedMigrations.length + 1;
    version <= latestVersion;
    version++
  ) {
    final sql = await loadSql(version);

    await db.transaction(() async {
      final alreadyApplied = await db
          .customSelect(
            'SELECT version FROM ferux_migrations WHERE version = ?',
            variables: [Variable.withInt(version)],
          )
          .getSingleOrNull();

      if (alreadyApplied != null) return;

      await db.customStatement(sql);
      await db.customStatement(
        'INSERT INTO ferux_migrations (version) VALUES (?)',
        [version],
      );
    });
  }
}
