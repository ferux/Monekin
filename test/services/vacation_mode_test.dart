import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_tags.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';

void main() {
  final trip = Tag(id: 'trip', name: 'Holiday', color: '4385be');
  final food = Tag(id: 'food', name: 'Food', color: '817abc');

  test('only one-time expenses get the vacation tag', () {
    final tags = TransactionFormTags()..vacationTag = trip;
    for (final type in TransactionType.values) {
      expect(
        tags.automaticTagFor(type, recurrent: false),
        type == TransactionType.expense ? trip : null,
      );
      expect(tags.automaticTagFor(type, recurrent: true), isNull);
    }
  });

  test('changing other tags does not turn the trip into a reusable tag', () {
    final tags = TransactionFormTags()..vacationTag = trip;
    tags.update([food, trip], automaticTag: trip);

    expect(tags.selected, [food]);
    expect(
      tags.automaticTagFor(TransactionType.expense, recurrent: false),
      trip,
    );

    tags.update([food], automaticTag: trip);
    expect(tags.vacationTag, isNull);
    expect(tags.selected, [food]);
  });

  test('a default tag matching the trip is included only once', () {
    final tags = TransactionFormTags()
      ..vacationTag = trip
      ..selected = [trip];
    expect(
      tags.automaticTagFor(TransactionType.expense, recurrent: false),
      isNull,
    );
    expect(tags.selected, [trip]);
    tags.update([], automaticTag: null);
    expect(
      tags.automaticTagFor(TransactionType.expense, recurrent: false),
      isNull,
    );
  });

  test(
    'an enabled legacy tag can be stopped and resumed with one action',
    () async {
      final db = AppDB.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final tags = TagService.forTesting(db);
      await tags.insertTag(trip);

      final mode = tags.watchVacationMode();
      expect(await mode.first, (tag: null, isEnabled: false));
      await tags.enableRememberedVacationTag();
      expect(await mode.first, (tag: null, isEnabled: false));

      await db.customStatement(
        "INSERT INTO ferux_settings VALUES ('vacationTagId', ?)",
        [trip.id],
      );
      db.markTablesUpdated([db.tags]);
      expect(await mode.first, (tag: trip, isEnabled: true));

      final stopped = mode.firstWhere((mode) => !mode.isEnabled);
      await tags.setVacationTag(null);
      expect(await stopped, (tag: trip, isEnabled: false));
      expect(await tags.watchVacationTag().first, isNull);

      await tags.setVacationTag(null);
      final resumed = mode.firstWhere((mode) => mode.isEnabled);
      await tags.enableRememberedVacationTag();
      expect(await resumed, (tag: trip, isEnabled: true));
      expect(await tags.watchVacationTag().first, trip);
    },
  );

  test('changing the selection preserves enabled or paused mode', () async {
    final db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final tags = TagService.forTesting(db);
    await tags.insertTag(trip);
    await tags.insertTag(food);

    final mode = tags.watchVacationMode();
    await tags.setVacationTag(trip);
    await tags.rememberVacationTag(food);
    expect(await mode.first, (tag: food, isEnabled: true));

    await tags.setVacationTag(null);
    await tags.rememberVacationTag(trip);
    expect(await mode.first, (tag: trip, isEnabled: false));

    await tags.enableRememberedVacationTag();
    expect(await mode.first, (tag: trip, isEnabled: true));
  });

  test(
    'deleting selected tags clears active and remembered selections',
    () async {
      final db = AppDB.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final tags = TagService.forTesting(db);
      await tags.insertTag(trip);
      await tags.insertTag(food);

      final mode = tags.watchVacationMode();
      await tags.setVacationTag(trip);
      await tags.deleteTag(trip.id);
      await tags.insertTag(trip);
      expect(await mode.first, (tag: null, isEnabled: false));

      await tags.rememberVacationTag(food);
      await tags.deleteTag(food.id);
      await tags.insertTag(food);
      await tags.enableRememberedVacationTag();
      expect(await mode.first, (tag: null, isEnabled: false));

      await db.customStatement(
        "INSERT INTO ferux_settings VALUES ('rememberedVacationTagId', 'missing-tag')",
      );
      await db.transaction(() => deleteOrphanedFeruxData(db));
      expect(
        await db.customSelect('SELECT * FROM ferux_settings').get(),
        isEmpty,
      );
    },
  );
}
