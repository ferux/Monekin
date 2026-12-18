import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/utils/converters/date_converters.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/utils/uuid.dart';

enum VacationValidationIssue {
  emptyName,
  forbiddenCharacter,
  reversedDates,
  duplicateName,
  overlappingDates,
}

class VacationValidationException implements Exception {
  const VacationValidationException(this.issue);

  final VacationValidationIssue issue;
}

class VacationService {
  VacationService._(this.db);
  static final instance = VacationService._(AppDB.instance);

  @visibleForTesting
  VacationService.forTesting(this.db);

  final AppDB db;

  static const _dates = DateTypeConverter();

  Stream<List<Vacation>> watchVacations() {
    return db
        .customSelect(
          '''
          SELECT tags.*, v.start_date, v.end_date
          FROM ferux_vacations v
          JOIN tags ON tags.id = v.tag_id
          ORDER BY v.start_date DESC, tags.name
          ''',
          readsFrom: {db.tags},
        )
        .map(
          (row) => Vacation(
            tag: Tag.fromTagInDB(db.tags.map(row.data)),
            startDate: _dates.fromSql(row.read<String>('start_date')),
            endDate: _dates.fromSql(row.read<String>('end_date')),
          ),
        )
        .watch();
  }

  Stream<Tag?> watchActiveTag(DateTime now) {
    return db
        .customSelect(
          '''
          SELECT tags.*
          FROM tags
          LEFT JOIN ferux_vacations v ON v.tag_id = tags.id
            AND ? BETWEEN v.start_date AND v.end_date
          WHERE v.tag_id IS NOT NULL OR tags.id = (
            SELECT value FROM ferux_settings WHERE key = 'vacationTagId'
          )
          ORDER BY v.tag_id IS NULL, v.start_date DESC
          LIMIT 1
          ''',
          variables: [Variable.withString(_dates.toSql(now.toLocal()))],
          readsFrom: {db.tags},
        )
        .watchSingleOrNull()
        .map(
          (row) => row == null ? null : Tag.fromTagInDB(db.tags.map(row.data)),
        );
  }

  Future<Vacation> createVacation({
    required String name,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    return db.transaction(() async {
      final trip = await _validateVacation(name, startDate, endDate);
      final tag = Tag(id: generateUUID(), name: trip.name, color: '1565C0');

      await db.into(db.tags).insert(tag);
      await db.customUpdate(
        'INSERT INTO ferux_vacations (tag_id, start_date, end_date) VALUES (?, ?, ?)',
        variables: [
          Variable.withString(tag.id),
          Variable.withString(trip.startDate),
          Variable.withString(trip.endDate),
        ],
        updates: {db.tags},
      );

      return Vacation(
        tag: tag,
        startDate: _dates.fromSql(trip.startDate),
        endDate: _dates.fromSql(trip.endDate),
      );
    });
  }

  Future<void> updateVacation(
    String id, {
    required String name,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    return db.transaction(() async {
      await _requireVacation(id);
      final trip = await _validateVacation(name, startDate, endDate, id: id);

      await (db.update(db.tags)..where((tag) => tag.id.equals(id))).write(
        TagsCompanion(name: Value(trip.name)),
      );
      await db.customUpdate(
        'UPDATE ferux_vacations SET start_date = ?, end_date = ? WHERE tag_id = ?',
        variables: [
          Variable.withString(trip.startDate),
          Variable.withString(trip.endDate),
          Variable.withString(id),
        ],
        updates: {db.tags},
      );
    });
  }

  Future<void> removeVacation(String id) async {
    await db.customUpdate(
      'DELETE FROM ferux_vacations WHERE tag_id = ?',
      variables: [Variable.withString(id)],
      updates: {db.tags},
    );
  }

  Future<void> addExpenses(String vacationId, Iterable<String> transactionIds) {
    return db.transaction(() async {
      await _requireVacation(vacationId);

      for (final transactionId in transactionIds.toSet()) {
        await db.customUpdate(
          '''
          INSERT INTO transactionTags (transactionID, tagID)
          SELECT t.id, ?
          FROM transactions t
          WHERE t.id = ? AND t.type = 'E' AND t.intervalPeriod IS NULL
            AND (t.status IS NULL OR t.status IN ('R', 'U'))
            AND NOT EXISTS (
              SELECT 1 FROM transactionTags
              WHERE transactionID = t.id AND tagID = ?
            )
          ''',
          variables: [
            Variable.withString(vacationId),
            Variable.withString(transactionId),
            Variable.withString(vacationId),
          ],
          updates: {db.transactionTags},
          updateKind: UpdateKind.insert,
        );
      }
    });
  }

  Future<void> removeExpense(String vacationId, String transactionId) {
    return db.transaction(() async {
      await _requireVacation(vacationId);
      await (db.delete(db.transactionTags)..where(
            (link) =>
                link.tagID.equals(vacationId) &
                link.transactionID.equals(transactionId),
          ))
          .go();
    });
  }

  Future<void> _requireVacation(String id) async {
    final trip = await db
        .customSelect(
          '''
      SELECT v.tag_id FROM ferux_vacations v
      JOIN tags ON tags.id = v.tag_id
      WHERE v.tag_id = ?
      ''',
          variables: [Variable.withString(id)],
        )
        .getSingleOrNull();

    if (trip == null) throw StateError('The vacation no longer exists.');
  }

  Future<({String name, String startDate, String endDate})> _validateVacation(
    String name,
    DateTime startDate,
    DateTime endDate, {
    String? id,
  }) async {
    final title = name.trim();
    final start = _dates.toSql(startDate);
    final end = _dates.toSql(endDate);

    if (title.isEmpty) {
      throw const VacationValidationException(
        VacationValidationIssue.emptyName,
      );
    }
    if (title.contains(';')) {
      throw const VacationValidationException(
        VacationValidationIssue.forbiddenCharacter,
      );
    }
    if (start.compareTo(end) > 0) {
      throw const VacationValidationException(
        VacationValidationIssue.reversedDates,
      );
    }

    final existingTag = await (db.select(
      db.tags,
    )..where((tag) => tag.name.equals(title))).getSingleOrNull();
    if (existingTag != null && existingTag.id != id) {
      throw const VacationValidationException(
        VacationValidationIssue.duplicateName,
      );
    }

    final overlap = await db
        .customSelect(
          '''
      SELECT tag_id FROM ferux_vacations
      WHERE start_date <= ? AND end_date >= ? AND tag_id IS NOT ?
      LIMIT 1
      ''',
          variables: [
            Variable.withString(end),
            Variable.withString(start),
            Variable<String>(id),
          ],
        )
        .getSingleOrNull();
    if (overlap != null) {
      throw const VacationValidationException(
        VacationValidationIssue.overlappingDates,
      );
    }

    return (name: title, startDate: start, endDate: end);
  }
}
