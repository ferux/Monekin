import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/ferux/ferux_migrations.dart';
import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/category/category_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/database/services/taxonomy/taxonomy_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/database/sql/initial/seed.dart';
import 'package:monekin/core/database/utils/converters/custom_enum_converter.dart';
import 'package:monekin/core/database/utils/converters/date_converters.dart';
import 'package:monekin/core/database/utils/converters/list_converters.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/asset.dart';
import 'package:monekin/core/models/asset/asset_type.enum.dart';
import 'package:monekin/core/models/asset/security_type.enum.dart';
import 'package:monekin/core/models/budget/budget.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/debt/debt.dart';
import 'package:monekin/core/models/debt/debt_direction.enum.dart';
import 'package:monekin/core/models/exchange-rate/exchange_rate.dart';
import 'package:monekin/core/models/filters/saved_filter.dart';
import 'package:monekin/core/models/goal/goal.dart';
import 'package:monekin/core/models/goal/goal_type.enum.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/utils/logger.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

part 'app_db.g.dart';

@DriftDatabase(
  include: {'sql/initial/tables.drift', 'sql/queries/select-full-data.drift'},
)
class AppDB extends _$AppDB {
  AppDB._({
    required this.dbName,
    required this.inMemory,
    required this.logStatements,
  }) : _importFile = null,
       super(openConnection(dbName, logStatements: logStatements));

  /// Opens a private working copy of a backup for validation and migration.
  AppDB.forImport(File file)
    : dbName = basename(file.path),
      inMemory = false,
      logStatements = false,
      _importFile = file,
      super(NativeDatabase.createInBackground(file));

  /// Overridable with `--dart-define=MONEKIN_DB_NAME=...` so tools (e.g. the
  /// store screenshots script) never touch the user's real database.
  static final AppDB instance = AppDB._(
    dbName: const String.fromEnvironment(
      'MONEKIN_DB_NAME',
      defaultValue: 'database.db',
    ),
    inMemory: false,
    logStatements: false,
  );

  /// Creates an isolated database backed by [executor] (typically
  /// `NativeDatabase.memory()`) for unit tests. Test databases apply the
  /// Ferux schema without seeding or migrating the upstream schema.
  @visibleForTesting
  AppDB.forTesting(super.executor)
    : dbName = 'test.db',
      inMemory = true,
      logStatements = false,
      _importFile = null;

  final String dbName;
  final bool inMemory;
  final bool logStatements;
  final File? _importFile;

  /// Get the path to the app user DB
  Future<String> get databasePath async =>
      _importFile?.path ??
      join((await getApplicationDocumentsDirectory()).path, dbName);

  /// Returns the database file instance
  Future<File> getDatabaseFile() async {
    return File(await databasePath);
  }

  Future<void> migrateDB(int from, int to) async {
    Logger.printDebug('Executing migrations from previous version [$from]...');

    final backupFile = _importFile == null
        ? await _backupBeforeMigration(from)
        : null;

    for (var i = from + 1; i <= to; i++) {
      Logger.printDebug('Migrating database to v$i...');

      final String initialSQL = await rootBundle.loadString(
        'assets/sql/migrations/v$i.sql',
      );

      // `PRAGMA foreign_keys` is a silent no-op inside a transaction, so we
      // strip any FK pragmas from the file and manage that state ourselves
      // around the transaction below.
      final statements = splitSQLStatements(initialSQL)
          .where(
            (s) => !RegExp(
              r'^\s*PRAGMA\s+foreign_keys',
              caseSensitive: false,
            ).hasMatch(s),
          )
          .toList();

      // FK enforcement must be toggled OUTSIDE the transaction.
      await customStatement('PRAGMA foreign_keys = OFF');

      try {
        // Apply the whole version atomically: every statement, the integrity
        // check and the version bump commit together, or the transaction
        // rolls all of them back. This guarantees the DB can never be left in
        // a partially-migrated ("middle") state.
        await transaction(() async {
          for (final sqlStatement in statements) {
            //Logger.printDebug(
            //  'Running migration statement: ${sqlStatement.substring(0, sqlStatement.length > 30 ? 30 : sqlStatement.length)}...',
            // );
            await customStatement(sqlStatement);
          }

          // Verify the FK-off table rebuilds left no dangling references.
          // Running this inside the transaction means a violation rolls the
          // whole version back instead of committing a corrupt schema.
          final fkViolations = await customSelect(
            'PRAGMA foreign_key_check',
          ).get();

          if (fkViolations.isNotEmpty) {
            throw StateError(
              '${fkViolations.length} foreign key violation(s) detected '
              'after migrating to v$i.',
            );
          }

          // Bump the stored version in the SAME transaction as the schema
          // changes, so version and schema are always consistent.
          await into(appData).insertOnConflictUpdate(
            AppDataData(
              appDataKey: AppDataKey.dbVersion,
              appDataValue: i.toString(),
            ),
          );
        });
      } catch (e, stackTrace) {
        // The failing version has been rolled back, so the DB is still at the
        // last fully-applied version. Stop here instead of running later
        // migrations on top of a version that never completed.
        Logger.printDebug('ERROR migrating database to v$i: $e');

        throw MigrationFailedException(
          targetVersion: i,
          cause: e,
          stackTrace: stackTrace,
          backupPath: backupFile?.path,
        );
      } finally {
        // Re-enable FK enforcement after the transaction, whatever happened.
        await customStatement('PRAGMA foreign_keys = ON');
      }
    }

    // Clean up the backup file if the migration was successful
    await backupFile?.delete();

    Logger.printDebug('Migration completed!');
  }

  Future<File> _backupBeforeMigration(int previousVersion) async {
    final path = await databasePath;
    final backupFile = File(
      join(
        dirname(path),
        '${basenameWithoutExtension(path)}.pre_migration_v$previousVersion.db',
      ),
    );

    if (await backupFile.exists()) {
      await backupFile.delete();
    }

    await customStatement('VACUUM INTO ?', [backupFile.path]);
    Logger.printDebug('Pre-migration backup created at ${backupFile.path}');

    return backupFile;
  }

  Future<void> validateImport() async {
    final nativeVersion = await customSelect('PRAGMA user_version')
        .map((row) => row.read<int>('user_version'))
        .getSingle();
    if (nativeVersion != schemaVersion) {
      throw StateError(
        'The selected database has an unexpected schema version.',
      );
    }

    final result = await customSelect('PRAGMA quick_check').getSingle();
    if (result.read<String>('quick_check') != 'ok' ||
        (await customSelect('PRAGMA foreign_key_check').get()).isNotEmpty) {
      throw StateError('The selected database failed its integrity check.');
    }

    for (final table in allTables) {
      final columns = table.$columns.map((column) => 'source."${column.name}"');
      await customSelect(
        'SELECT ${columns.join(', ')} '
        'FROM "${table.actualTableName}" AS source LIMIT 0',
      ).get();
    }

    await customSelect(
      'SELECT card_last_four, include_in_available, is_card '
      'FROM ferux_accounts LIMIT 0',
    ).get();
    await customSelect(
      'SELECT account_id, position, card_last_four FROM ferux_card_aliases LIMIT 0',
    ).get();
    await customSelect(
      'SELECT tag_id, start_date, end_date FROM ferux_vacations LIMIT 0',
    ).get();
    await customSelect(
      'SELECT currency_code, original_amount, estimated '
      'FROM ferux_transactions LIMIT 0',
    ).get();

    await customSelect(
      'SELECT child_id, parent_id FROM ferux_transaction_links LIMIT 0',
    ).get();
    await customSelect(
      'SELECT snapshot_id, security_id, price, rate, security_currency, '
      'account_currency, currencies_inferred FROM ferux_snapshot_prices LIMIT 0',
    ).get();

    // Decode the settings that the app reloads immediately after restore.
    await select(userSettings).get();
    await select(appData).get();
  }

  @override
  int get schemaVersion => 14;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      beforeOpen: (details) async {
        if (inMemory) {
          await migrateFerux(
            this,
            loadMigration: (version) =>
                File(feruxMigrationPath(version)).readAsString(),
          );
          return;
        }

        if ((details.versionBefore ?? 0) > schemaVersion) {
          throw StateError('The database requires a newer Monekin version.');
        }

        Logger.printDebug(
          'DB found! Version ${details.versionNow} (previous was ${details.versionBefore}). Path to DB -> ${await databasePath}',
        );

        if (details.wasCreated && _importFile == null) {
          Logger.printDebug('Executing seeders... Populating the database...');

          try {
            final initialDbSeedersStatements = [
              settingsInitialSeedSQL,
              appDataInitialSeedSQL(schemaVersion),
            ];

            for (final sqlStatement in initialDbSeedersStatements) {
              await customStatement(sqlStatement);
            }

            await CategoryService.instance.initializeCategories();
            await CurrencyService.instance.initializeCurrencies();

            Logger.printDebug('Initial data correctly inserted!');
          } catch (e) {
            Logger.printDebug('ERROR: $e');
            throw Exception(e);
          }
        }

        await customStatement('PRAGMA foreign_keys = ON');

        final versionRow =
            await (select(appData)..where(
                  (row) => row.appDataKey.equalsValue(AppDataKey.dbVersion),
                ))
                .getSingle();
        final dbVersion = int.parse(versionRow.appDataValue!);

        if (dbVersion > schemaVersion) {
          throw StateError('The database requires a newer Monekin version.');
        }

        if (dbVersion < schemaVersion) {
          await migrateDB(dbVersion, schemaVersion);
        }

        // Seed the built-in classification taxonomies when missing. This
        // single call covers both fresh installs and databases that just
        // gained the taxonomy tables via a migration (it no-ops otherwise).
        await TaxonomyService.forDatabase(this).ensureSeeded();

        await migrateFerux(this);
        await transaction(() => deleteOrphanedFeruxData(this));

        Logger.printDebug('DB Opened!');
      },
      onCreate: (m) async {
        if (_importFile != null) {
          final appDataTables = await customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'appData'",
          ).get();

          if (appDataTables.isEmpty) {
            throw StateError('The selected file is not a Monekin database.');
          }

          return;
        }

        Logger.printDebug('Creating database tables...');

        // Create all tables from `sql/initial/tables.drift`. We have also the schema in SQLite format in the assets folder
        await m.createAll();

        Logger.printDebug('Database tables created!');
      },
      onUpgrade: (m, from, to) {
        // The migration (if applied) is already done when the DB is opened. For instance, we have nothing to do here.
        return Future(() => null);
      },
    );
  }
}

/// Thrown when a database migration could not be completed.
///
/// When this is raised the database is left at the last version that was
/// applied successfully (the failing version is always rolled back), so the
/// user's data stays consistent. Callers should surface a controlled error to
/// the user instead of letting it crash the app silently.
class MigrationFailedException implements Exception {
  MigrationFailedException({
    required this.targetVersion,
    required this.cause,
    this.stackTrace,
    this.backupPath,
  });

  /// The version the migration was trying to reach when it failed.
  final int targetVersion;

  /// The underlying error that caused the migration to fail.
  final Object cause;

  final StackTrace? stackTrace;

  /// Path to the pre-migration backup kept on disk, if one was created.
  final String? backupPath;

  @override
  String toString() =>
      'MigrationFailedException: failed to migrate the database to '
      'v$targetVersion. The database was left at the last successfully '
      'applied version.'
      '${backupPath != null ? ' A backup was kept at $backupPath.' : ''} '
      'Cause: $cause';
}

LazyDatabase openConnection(String dbName, {bool logStatements = false}) {
  return LazyDatabase(() async {
    // Should be in the same route as the indicated in the databasePath getter of the AppDB class
    final file = File(
      join((await getApplicationDocumentsDirectory()).path, dbName),
    );

    return NativeDatabase.createBackgroundConnection(
      file,
      logStatements: logStatements,
    );
  });
}

/// Splits a string containing multiple SQL statements into a list of individual statements.
///
/// This function takes a string of SQL commands separated by semicolons and
/// splits them into individual statements.
///
/// Example:
/// ```dart
/// String sql = "CREATE TABLE users (id INT); INSERT INTO users (id) VALUES (1);";
/// List<String> statements = splitSQLStatements(sql);
/// Logger.printDebug(statements); // Output: ["CREATE TABLE users (id INT)", "INSERT INTO users (id) VALUES (1)"]
/// ```
///
/// [sqliteStr] - The input string containing multiple SQL statements.
///
/// Returns a list of individual SQL statements.
List<String> splitSQLStatements(String sqliteStr) {
  return sqliteStr
      .split(RegExp(r';\s'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}
