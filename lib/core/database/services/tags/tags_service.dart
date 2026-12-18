import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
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

  Stream<Tag?> watchVacationTag() {
    return db
        .customSelect(
          'SELECT t.* FROM tags t JOIN ferux_settings s ON s.value = t.id '
          "WHERE s.key = 'vacationTagId'",
          readsFrom: {db.tags},
        )
        .watchSingleOrNull()
        .map(
          (row) => row == null ? null : Tag.fromTagInDB(db.tags.map(row.data)),
        );
  }

  Future<void> setVacationTag(Tag? tag) async {
    if (tag == null) {
      await db.customUpdate(
        "DELETE FROM ferux_settings WHERE key = 'vacationTagId'",
        updates: {db.tags},
      );
      return;
    }

    await db.customUpdate(
      'INSERT OR REPLACE INTO ferux_settings (key, value) '
      "SELECT 'vacationTagId', id FROM tags WHERE id = ?",
      variables: [Variable.withString(tag.id)],
      updates: {db.tags},
    );
  }

  Future<int> deleteTag(String tagId) {
    return db.transaction(() async {
      await db.customUpdate(
        "DELETE FROM ferux_settings WHERE key = 'vacationTagId' AND value = ?",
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
