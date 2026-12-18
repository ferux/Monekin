import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/ferux/ferux_data.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';

const _currency = CurrencyInDB(
  code: 'EUR',
  symbol: '€',
  name: 'Euro',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

void main() {
  late AppDB db;
  late AccountService service;

  setUp(() async {
    db = AppDB.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    service = AccountService.forTesting(db);

    await db.customStatement('PRAGMA foreign_keys = ON');
    await db.into(db.currencies).insert(_currency);
  });

  test('moving to a group with a legacy duplicate preserves the card', () async {
    await service.insertAccount(
      _account(id: 'legacy', name: 'Main', group: 'A', cardLastFour: null),
    );
    await service.insertAccount(
      _account(name: 'B.Main', group: 'B', includeInAvailable: false),
    );

    await expectLater(
      service.updateAccount(_account(name: 'A.Main', group: 'A')),
      throwsA(isA<AccountNameConflict>()),
    );

    final card = (await service.getAccountById('card').first)!;
    expect(card.fullName, 'B.Main');
    expect(card.cardLastFour, '0042');
    expect(card.includeInAvailable, isFalse);
  });

  test('keeps leading zeroes and watches the available flag', () async {
    await service.insertAccount(_account());

    final changes = service.getAccountById('card');
    final initial = (await changes.first)!;
    final available = service.watchAvailableAccountIds();
    expect(await available.first, ['card']);
    expect(initial.cardLastFour, '0042');
    expect(initial.includeInAvailable, isTrue);

    final excluded = changes.firstWhere(
      (account) => account?.includeInAvailable == false,
    );
    final noAvailableAccounts = available.firstWhere((ids) => ids.isEmpty);
    await service.updateAccount(_account(includeInAvailable: false));
    expect((await excluded)?.cardLastFour, '0042');
    expect(await noAvailableAccounts, isEmpty);

    await service.updateAccount(initial.copyWith(iniValue: 200));
    expect((await changes.first)?.includeInAvailable, isFalse);
  });

  test('invalid card digits roll back the account update', () async {
    await service.insertAccount(_account());

    await expectLater(
      service.updateAccount(_account(name: 'New name', cardLastFour: '42')),
      throwsException,
    );

    final saved = (await service.getAccountById('card').first)!;
    expect(saved.name, 'Card');
    expect(saved.cardLastFour, '0042');
  });

  test(
    'deleting an account clears its extension and cascaded receipts',
    () async {
      await service.insertAccount(_account());
      await db
          .into(db.categories)
          .insert(
            const CategoryInDB(
              id: 'category',
              displayOrder: 0,
              name: 'Category',
              iconId: 'wallet',
              color: '#4385be',
              type: CategoryType.E,
            ),
          );
      await db
          .into(db.transactions)
          .insert(
            TransactionInDB(
              id: 'purchase',
              date: DateTime(2026),
              accountID: 'card',
              categoryID: 'category',
              value: -44,
              type: TransactionType.expense,
              isHidden: false,
            ),
          );
      await db.customStatement('''
      INSERT INTO ferux_transactions (transaction_id, currency_code, original_amount)
      VALUES ('purchase', 'USD', 50)
    ''');

      await service.deleteAccount('card');

      expect(
        await db.customSelect('SELECT * FROM ferux_accounts').get(),
        isEmpty,
      );
      expect(
        await db.customSelect('SELECT * FROM ferux_transactions').get(),
        isEmpty,
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );

  test('clears user options while retaining the migration history', () async {
    await service.insertAccount(_account(includeInAvailable: false));
    await db.customStatement(
      "INSERT INTO ferux_settings VALUES ('vacationTagId', 'tag-1')",
    );

    await db.transaction(() async {
      await db.delete(db.accounts).go();
      await clearFeruxData(db);
    });

    await service.insertAccount(_account(cardLastFour: null));
    final recreated = (await service.getAccountById('card').first)!;
    expect(recreated.cardLastFour, isNull);
    expect(recreated.includeInAvailable, isTrue);
    expect(
      await db.customSelect('SELECT * FROM ferux_settings').get(),
      isEmpty,
    );
    expect(
      await db.customSelect('SELECT * FROM ferux_migrations').get(),
      hasLength(3),
    );
  });
}

Account _account({
  String id = 'card',
  String? group,
  String name = 'Card',
  String? cardLastFour = '0042',
  bool includeInAvailable = true,
}) => Account(
  id: id,
  groupName: group,
  name: name,
  iniValue: 100,
  date: DateTime(2026),
  type: AccountType.money,
  displayOrder: 0,
  iconId: 'wallet',
  currency: _currency,
  cardLastFour: cardLastFour,
  includeInAvailable: includeInAvailable,
);
