import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/date-utils/periodicity.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/models/vacation/vacation.dart';

void main() {
  late AppDB db;
  late VacationService vacations;
  late TagService tags;

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    vacations = VacationService.forTesting(db);
    tags = TagService.forTesting(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
  });

  Future<Vacation> createTrip({
    String name = 'Vacation',
    int start = 10,
    int end = 12,
  }) {
    return vacations.createVacation(
      name: name,
      startDate: DateTime(2026, 4, start),
      endDate: DateTime(2026, 4, end),
    );
  }

  test(
    'prefers the dated trip on both end days and falls back outside them',
    () async {
      final indefinite = Tag(id: 'legacy', name: 'Time off', color: '1565C0');
      await tags.insertTag(indefinite);
      await tags.setVacationTag(indefinite);
      final trip = await createTrip();

      for (final (date, tagId) in [
        (DateTime(2026, 4, 9, 23, 59), indefinite.id),
        (DateTime(2026, 4, 10), trip.id),
        (DateTime(2026, 4, 12, 23, 59).toUtc(), trip.id),
        (DateTime(2026, 4, 13), indefinite.id),
      ]) {
        expect((await vacations.watchActiveTag(date).first)?.id, tagId);
      }
      expect(trip.includesDate(DateTime(2026, 4, 12, 23).toUtc()), isTrue);
      expect(trip.includesDate(DateTime(2026, 4, 13)), isFalse);

      await tags.setVacationTag(null);
      expect(
        (await vacations.watchActiveTag(DateTime(2026, 4, 12)).first)?.id,
        trip.id,
      );
      expect(
        await vacations.watchActiveTag(DateTime(2026, 4, 13)).first,
        isNull,
      );

      await tags.enableRememberedVacationTag();
      expect(
        (await vacations.watchActiveTag(DateTime(2026, 4, 12)).first)?.id,
        trip.id,
      );
      expect(
        (await vacations.watchActiveTag(DateTime(2026, 4, 13)).first)?.id,
        indefinite.id,
      );
    },
  );

  test(
    'validates names and dates, rejects overlaps and allows adjacent days',
    () async {
      final trip = await createTrip();
      Matcher issue(VacationValidationIssue value) =>
          isA<VacationValidationException>().having(
            (e) => e.issue,
            'issue',
            value,
          );

      await expectLater(
        createTrip(name: ' ', start: 14, end: 15),
        throwsA(issue(VacationValidationIssue.emptyName)),
      );
      await expectLater(
        createTrip(name: 'Trip; invalid', start: 14, end: 15),
        throwsA(issue(VacationValidationIssue.forbiddenCharacter)),
      );
      await expectLater(
        createTrip(name: 'Reverse', start: 15, end: 14),
        throwsA(issue(VacationValidationIssue.reversedDates)),
      );
      await expectLater(
        createTrip(name: 'Vacation', start: 14, end: 15),
        throwsA(issue(VacationValidationIssue.duplicateName)),
      );
      await expectLater(
        createTrip(name: 'Overlap', start: 12, end: 14),
        throwsA(issue(VacationValidationIssue.overlappingDates)),
      );
      final adjacent = await createTrip(name: 'Adjacent', start: 13, end: 14);

      await expectLater(
        vacations.updateVacation(
          trip.id,
          name: 'Should not be saved',
          startDate: DateTime(2026, 4, 10),
          endDate: DateTime(2026, 4, 13),
        ),
        throwsA(issue(VacationValidationIssue.overlappingDates)),
      );
      final saved = await vacations.watchVacations().first;
      expect(saved.map((trip) => trip.id), [adjacent.id, trip.id]);
      expect(saved.map((trip) => trip.name), ['Adjacent', 'Vacation']);
      expect(await db.select(db.tags).get(), hasLength(2));
    },
  );

  test(
    'renames the trip and its linked expense tag without changing the tag ID',
    () async {
      final trip = await createTrip();
      await _seedLedger(db);
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: 'rail-ticket',
              date: DateTime(2026, 4, 1),
              accountID: 'account',
              categoryID: 'category',
              value: -50,
              type: TransactionType.expense,
              isHidden: false,
            ),
          );
      await vacations.addExpenses(trip.id, ['rail-ticket']);
      final expense = TransactionService.forTesting(db)
          .getTransactionById('rail-ticket');

      final originalTag = (await expense.first)!.tags.single;
      expect((originalTag.id, originalTag.name), (trip.id, trip.name));

      final renamed = vacations.watchVacations().firstWhere(
        (trips) => trips.any((trip) => trip.name == 'Kyoto'),
      );
      await vacations.updateVacation(
        trip.id,
        name: 'Kyoto',
        startDate: DateTime(2026, 4, 11),
        endDate: DateTime(2026, 4, 12),
      );
      expect((await renamed).single.id, trip.id);
      final renamedTag = (await expense.first)!.tags.single;
      expect((renamedTag.id, renamedTag.name), (trip.id, 'Kyoto'));
      expect(
        await vacations.watchActiveTag(DateTime(2026, 4, 10)).first,
        isNull,
      );

      await tags.updateTag(trip.tag.copyWith(name: 'Kyoto in spring'));
      expect(
        (await vacations.watchVacations().first).single.name,
        'Kyoto in spring',
      );

      await vacations.removeVacation(trip.id);
      expect(await vacations.watchVacations().first, isEmpty);
      expect((await tags.getTags().first).single.id, trip.id);
      final retainedTag = (await expense.first)!.tags.single;
      expect((retainedTag.id, retainedTag.name), (trip.id, 'Kyoto in spring'));
    },
  );

  test('manual linking accepts posted outside-date expenses and preserves other tags', () async {
    final trip = await createTrip();
    await tags.insertTag(
      Tag(id: 'existing', name: 'Existing', color: '1565C0'),
    );
    await _seedLedger(db);
    for (final (id, type, status, interval) in [
      ('ticket', TransactionType.expense, null, null),
      ('posted', TransactionType.expense, TransactionStatus.reconciled, null),
      ('pending', TransactionType.expense, TransactionStatus.pending, null),
      ('voided', TransactionType.expense, TransactionStatus.voided, null),
      ('income', TransactionType.income, null, null),
      ('template', TransactionType.expense, null, Periodicity.month),
    ]) {
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: id,
              date: DateTime(2026, 4, 1),
              accountID: 'account',
              categoryID: 'category',
              value: type == TransactionType.expense ? -50 : 50,
              type: type,
              status: status,
              isHidden: false,
              intervalPeriod: interval,
              intervalEach: interval == null ? null : 1,
            ),
          );
    }
    await tags.linkTagsToTransaction(
      transactionId: 'ticket',
      tagIds: ['existing'],
    );

    await vacations.addExpenses(trip.id, [
      'ticket',
      'posted',
      'ticket',
      'pending',
      'voided',
      'income',
      'template',
      'deleted',
    ]);
    await vacations.addExpenses(trip.id, ['ticket']);

    expect(
      (await db.select(db.transactionTags).get()).map(
        (link) => (link.transactionID, link.tagID),
      ),
      unorderedEquals([
        ('ticket', 'existing'),
        ('ticket', trip.id),
        ('posted', trip.id),
      ]),
    );

    await vacations.removeExpense(trip.id, 'ticket');
    expect(
      (await db.select(db.transactionTags).get()).map(
        (link) => (link.transactionID, link.tagID),
      ),
      unorderedEquals([('ticket', 'existing'), ('posted', trip.id)]),
    );

    await vacations.removeVacation(trip.id);
    expect(
      (await db.select(db.transactionTags).get()).map(
        (link) => (link.transactionID, link.tagID),
      ),
      unorderedEquals([('ticket', 'existing'), ('posted', trip.id)]),
    );
    await expectLater(
      vacations.addExpenses(trip.id, ['ticket']),
      throwsStateError,
    );
  });

  test(
    'tag deletion, orphan cleanup and reset clear vacation schedules',
    () async {
      final removedTag = await createTrip();
      await tags.deleteTag(removedTag.id);
      expect(
        await db.customSelect('SELECT tag_id FROM ferux_vacations').get(),
        isEmpty,
      );

      await db.customStatement(
        "INSERT INTO ferux_vacations VALUES ('missing-tag', '2026-04-10', '2026-04-12')",
      );
      await db.transaction(() => deleteOrphanedFeruxData(db));
      expect(
        await db.customSelect('SELECT tag_id FROM ferux_vacations').get(),
        isEmpty,
      );

      await createTrip();
      await db.transaction(() => clearFeruxData(db));
      expect(await vacations.watchVacations().first, isEmpty);
      expect(
        await db.customSelect('SELECT version FROM ferux_migrations').get(),
        hasLength(5),
      );
    },
  );
}

Future<void> _seedLedger(AppDB db) async {
  await db
      .into(db.currencies)
      .insert(
        const CurrencyInDB(
          code: 'EUR',
          name: 'Euro',
          symbol: '€',
          decimalPlaces: 2,
          isDefault: true,
          type: 0,
        ),
      );
  await db
      .into(db.accounts)
      .insert(
        AccountInDB(
          id: 'account',
          name: 'Test account',
          date: DateTime(2026, 1),
          iniValue: 0,
          type: AccountType.money,
          trackingMode: AccountTrackingMode.transactions,
          isSaving: false,
          iconId: 'wallet',
          displayOrder: 0,
          currencyId: 'EUR',
        ),
      );
  await db
      .into(db.categories)
      .insert(
        const CategoryInDB(
          id: 'category',
          name: 'Other',
          iconId: 'wallet',
          color: '#4385be',
          displayOrder: 0,
          type: CategoryType.E,
        ),
      );
}
