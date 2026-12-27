import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/tags/tag.dart';

class TagService {
  final AppDB db;

  TagService._(this.db);
  static final TagService instance = TagService._(AppDB.instance);

  @visibleForTesting
  TagService.forTesting(this.db);

  Future<int> insertTag(TagInDB tag) {
    return db.into(db.tags).insert(tag);
  }

  Future<bool> updateTag(TagInDB tag) {
    return db.update(db.tags).replace(tag);
  }

  Stream<Tag?> watchVacationTag() =>
      watchVacationMode().map((mode) => mode.isEnabled ? mode.tag : null);

  Stream<({Tag? tag, bool isEnabled})> watchVacationMode() {
    return db
        .customSelect(
          '''
          SELECT tags.*, settings.key = 'vacationTagId' AS is_enabled
          FROM ferux_settings settings
          JOIN tags ON tags.id = settings.value
          WHERE settings.key IN ('vacationTagId', 'rememberedVacationTagId')
          ORDER BY is_enabled DESC
          LIMIT 1
          ''',
          readsFrom: {db.tags},
        )
        .watchSingleOrNull()
        .map(
          (row) => (
            tag: row == null ? null : Tag.fromTagInDB(db.tags.map(row.data)),
            isEnabled: row?.read<int>('is_enabled') == 1,
          ),
        );
  }

  Future<void> setVacationTag(Tag? tag) async {
    if (tag != null) {
      await _saveVacationSelection(tag, enable: true);
      return;
    }

    await db.customUpdate(
      '''
      UPDATE OR REPLACE ferux_settings
      SET key = 'rememberedVacationTagId'
      WHERE key = 'vacationTagId'
      ''',
      updates: {db.tags},
    );
  }

  Future<void> enableRememberedVacationTag() async {
    await db.customUpdate(
      '''
      UPDATE OR IGNORE ferux_settings
      SET key = 'vacationTagId'
      WHERE key = 'rememberedVacationTagId'
        AND EXISTS (SELECT 1 FROM tags WHERE tags.id = ferux_settings.value)
      ''',
      updates: {db.tags},
    );
  }

  Future<void> rememberVacationTag(Tag tag) =>
      _saveVacationSelection(tag, enable: false);

  Future<void> _saveVacationSelection(Tag tag, {required bool enable}) {
    return db.transaction(() async {
      final saved = await db.customUpdate(
        '''
        INSERT OR REPLACE INTO ferux_settings (key, value)
        SELECT CASE
          WHEN ? OR EXISTS (
            SELECT 1 FROM ferux_settings WHERE key = 'vacationTagId'
          ) THEN 'vacationTagId'
          ELSE 'rememberedVacationTagId'
        END, tags.id
        FROM tags WHERE tags.id = ?
        ''',
        variables: [Variable.withBool(enable), Variable.withString(tag.id)],
        updates: {db.tags},
      );
      if (saved == 0) return;

      await db.customUpdate(
        '''
        DELETE FROM ferux_settings
        WHERE key = 'rememberedVacationTagId'
          AND EXISTS (SELECT 1 FROM ferux_settings WHERE key = 'vacationTagId')
        ''',
        updates: {db.tags},
      );
    });
  }

  Future<int> deleteTag(String tagId) {
    return db.transaction(() async {
      await db.customUpdate(
        '''
        DELETE FROM ferux_settings
        WHERE key IN ('vacationTagId', 'rememberedVacationTagId') AND value = ?
        ''',
        variables: [Variable.withString(tagId)],
        updates: {db.tags},
      );

      await db.customUpdate(
        'DELETE FROM ferux_vacations WHERE tag_id = ?',
        variables: [Variable.withString(tagId)],
        updates: {db.tags},
      );

      return (db.delete(db.tags)..where((tbl) => tbl.id.equals(tagId))).go();
    });
  }

  Future<void> replaceTransactionTags(
    Map<String, List<String>> tagsByTransaction,
  ) {
    return db.transaction(() async {
      if (tagsByTransaction.isEmpty) return;

      final count = db.transactions.id.count();
      final selected =
          await (db.selectOnly(db.transactions)
                ..addColumns([count])
                ..where(db.transactions.id.isIn(tagsByTransaction.keys)))
              .getSingle();
      if (selected.read(count) != tagsByTransaction.length) {
        throw const MissingTransactionException();
      }

      for (final entry in tagsByTransaction.entries) {
        await unlinkTagsFromTransaction(transactionId: entry.key);
        await linkTagsToTransaction(
          transactionId: entry.key,
          tagIds: entry.value,
        );
      }
    });
  }

  Future<void> linkTagsToTransaction({
    required String transactionId,
    required List<String> tagIds,
  }) {
    return db.batch((batch) {
      for (final tagId in tagIds.toSet()) {
        batch.insert(
          db.transactionTags,
          TransactionTag(transactionID: transactionId, tagID: tagId),
          mode: InsertMode.insertOrIgnore,
        );
      }
    });
  }

  Future<void> unlinkTagsFromTransaction({required String transactionId}) {
    return (db.delete(
      db.transactionTags,
    )..where((tbl) => tbl.transactionID.equals(transactionId))).go();
  }

  Stream<List<Tag>> getTags({
    Expression<bool> Function(Tags)? filter,
    int? limit,
    int? offset,
  }) {
    limit ??= -1;

    return (db.select(db.tags)
          ..where(filter ?? (tbl) => const CustomExpression('(TRUE)'))
          ..orderBy([(acc) => OrderingTerm.asc(acc.displayOrder)])
          ..limit(limit, offset: offset))
        .watch()
        .map((event) => event.map((e) => Tag.fromTagInDB(e)).toList());
  }
}
