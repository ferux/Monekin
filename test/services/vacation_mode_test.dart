import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/transactions/form/state/transaction_form_tags.dart';
import 'package:monekin/core/database/app_db.dart';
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

  test('vacation follows the selected tag until disabled or deleted', () async {
    final db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final tags = TagService.forTesting(db);
    await tags.insertTag(trip);
    await tags.insertTag(food);

    expect(await tags.watchVacationTag().first, isNull);
    await tags.setVacationTag(trip);
    expect((await tags.watchVacationTag().first)?.id, trip.id);

    await tags.setVacationTag(null);
    expect(await tags.watchVacationTag().first, isNull);
    await tags.setVacationTag(food);
    await tags.deleteTag(trip.id);
    expect((await tags.watchVacationTag().first)?.id, food.id);

    await tags.deleteTag(food.id);
    await tags.insertTag(food);
    expect(await tags.watchVacationTag().first, isNull);
  });
}
