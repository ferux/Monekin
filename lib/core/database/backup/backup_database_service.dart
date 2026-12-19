import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/backup/auto_backup_service.dart';
import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/main.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

class BackupDatabaseService {
  AppDB db = AppDB.instance;

  File createAndReturnFile({
    required String exportPath,
    required String fileName,
  }) {
    String downloadPath = path.join(exportPath, fileName);

    File downloadFile = File(downloadPath);

    if (!downloadFile.existsSync()) {
      downloadFile.createSync(recursive: true);
    }

    return downloadFile;
  }

  Future<File> exportDatabaseFile(String exportPath) async {
    List<int> dbFileInBytes = await getDbFileInBytes();

    final file = createAndReturnFile(
      exportPath: exportPath,
      fileName:
          "monekin-${DateFormat('yyyyMMdd-Hms').format(DateTime.now())}.db",
    );

    return file.writeAsBytes(dbFileInBytes, mode: FileMode.write);
  }

  Future<Uint8List> getDbFileInBytes() async {
    final workDirectory = await Directory.systemTemp.createTemp(
      'monekin-backup-',
    );
    final snapshot = File(path.join(workDirectory.path, 'snapshot.db'));

    try {
      await db.customStatement('VACUUM INTO ?', [snapshot.path]);
      return await snapshot.readAsBytes();
    } finally {
      await workDirectory.delete(recursive: true);
    }
  }

  /// Saves when the last backup of the database was made and how many
  /// transactions it had, to know later how many changes are not backed up.
  /// Should be called every time a `.db` backup is completed.
  Future<void> recordBackupDone({DateTime? date}) async {
    final appData = AppDataService.instance;

    final transactionCount = await TransactionService.instance
        .countTransactions(convertToPreferredCurrency: false)
        .first;

    await appData.setItem(
      AppDataKey.lastExportDate,
      (date ?? DateTime.now()).toIso8601String(),
    );
    await appData.setItem(
      AppDataKey.lastBackupTransactionCount,
      transactionCount.toString(),
    );
    await appData.setItem(AppDataKey.backupReminderSnoozedUntil, null);
  }

  String createCsvFromTransactions(
    List<MoneyTransaction> data, {
    String format = 'csv',
    String fieldSeparator = ',',
    String listSeparator = '|',
  }) {
    final dateFormatter = DateFormat('yyyy-MM-dd HH:mm:ss');
    final hasGroups = data.any(
      (transaction) =>
          transaction.account.groupName?.isNotEmpty == true ||
          transaction.receivingAccount?.groupName?.isNotEmpty == true,
    );
    final processedData = <List<String?>>[
      // Header
      [
        'ID',
        'Amount',
        'Date',
        'Title',
        'Note',
        'Account',
        'Currency',
        'Category',
        'Subcategory',
        'Tags',
        if (hasGroups) 'Account group',
      ],
    ];

    for (final transaction in data) {
      final category = transaction.category;

      List<String> buildRow(double amount, Account account) => [
        // ID
        transaction.id,
        // Amount
        amount.toStringAsFixed(2),
        // Date
        dateFormatter.format(transaction.date),
        // Title
        transaction.title ?? '',
        // Notes
        transaction.notes ?? '',
        // Account
        account.fullName,
        // Currency
        account.currencyId,
        // Category
        if (transaction.isTransfer)
          'TRANSFER'
        else if (transaction.isInvestment)
          'INVESTMENT'
        else
          category?.parentCategory?.name ?? category?.name ?? '',
        // Subcategory
        category?.parentCategory != null ? category!.name : '',
        // Tags
        transaction.tags.map((e) => e.name).join(listSeparator),
        if (hasGroups) account.groupName ?? '',
      ];

      if (transaction.isTransfer) {
        // One row per account, signed so each account's rows add up
        processedData.add(buildRow(-transaction.value, transaction.account));
        processedData.add(
          buildRow(
            transaction.valueInDestiny ?? transaction.value,
            transaction.receivingAccount!,
          ),
        );
      } else {
        processedData.add(buildRow(transaction.value, transaction.account));
      }
    }
    final csvData = Csv(fieldDelimiter: fieldSeparator).encode(processedData);
    return csvData;
  }

  Future<File> exportSpreadsheet(
    String exportPath,
    List<MoneyTransaction> data,
  ) async {
    final csvData = createCsvFromTransactions(data);

    final file = createAndReturnFile(
      exportPath: exportPath,
      fileName:
          "Transactions-${DateFormat('yyyyMMdd-Hms').format(DateTime.now())}.csv",
    );

    return file.writeAsString(csvData, mode: FileMode.writeOnly);
  }

  /// Imports a database file selected by the user. Returns true if the import was successful,
  /// false if no file was selected.
  Future<bool> importDatabase() async {
    final selectedFile = await pickAndReadSingleFile(
      type: Platform.isWindows ? FileType.custom : FileType.any,
      allowedExtensions: Platform.isWindows ? ['db'] : null,
    );

    if (selectedFile == null) {
      return false;
    }

    await restoreDatabaseFile(selectedFile);

    // The cached settings and app data still belong to the replaced database
    await UserSettingService.instance.initializeGlobalStateMap();
    await AppDataService.instance.initializeGlobalStateMap();
    await AutoBackupService.instance.resetAfterRestore();
    appStateKey.currentState?.refreshAppState();

    return true;
  }

  Future<void> restoreDatabaseFile(File selectedFile) async {
    final destinationPath = await db.databasePath;
    final workDirectory = await Directory.systemTemp.createTemp(
      'monekin-import-',
    );
    final stagedPath = path.join(workDirectory.path, 'import.db');
    final sourcePath = selectedFile.path;

    try {
      await _snapshotBackupFile(sourcePath, stagedPath);

      final stagedDatabase = AppDB.forImport(File(stagedPath));
      try {
        await stagedDatabase.validateImport();
      } on DriftRemoteException catch (error, stack) {
        // A beforeOpen error crosses both the migration and query boundaries.
        Object cause = error;
        var causeStack = stack;
        while (cause is DriftRemoteException) {
          causeStack = cause.remoteStackTrace ?? causeStack;
          cause = cause.remoteCause;
        }
        Error.throwWithStackTrace(cause, causeStack);
      } finally {
        await stagedDatabase.close();
      }

      await db.customSelect('SELECT 1').get();
      await _replaceDatabaseContents(stagedPath, destinationPath);
      db.markTablesUpdated(db.allTables);
    } finally {
      await workDirectory.delete(recursive: true);
    }
  }

  Future<File?> pickAndReadSingleFile({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    final result = await FilePicker.pickFiles(
      type: type,
      allowedExtensions: allowedExtensions,
      allowMultiple: false,
    );

    if (result == null) {
      return null;
    }

    return File(result.files.single.path!);
  }

  Future<List<List<String>>> processCsv(String csvData) async {
    return csv
        .decode(csvData)
        .map((row) => row.map((e) => e.toString()).toList())
        .toList();
  }
}

Future<void> _snapshotBackupFile(String sourcePath, String destinationPath) =>
    Isolate.run(() {
      final source = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
      try {
        source.execute('VACUUM INTO ?', [destinationPath]);
      } finally {
        source.close();
      }
    });

Future<void> _replaceDatabaseContents(
  String sourcePath,
  String destinationPath,
) => Isolate.run(() async {
  final source = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
  try {
    final destination = sqlite3.open(destinationPath, mode: OpenMode.readWrite);
    try {
      destination.execute('PRAGMA busy_timeout = 5000');
      await source.backup(destination, nPage: -1).drain<void>();
    } finally {
      destination.close();
    }
  } finally {
    source.close();
  }
});
