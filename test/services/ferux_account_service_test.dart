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

  test(
    'moving to a group with a legacy duplicate preserves the card',
    () async {
      await service.insertAccount(
        _account(
          id: 'legacy',
          name: 'Main',
          group: 'A',
          isCard: false,
          cardLastFour: null,
        ),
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
    },
  );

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

  test('preserves ordered aliases and watches alias-only edits', () async {
    await service.insertAccount(
      _account(cardAliases: ['0007', '9999', '0123']),
    );
    await service.insertAccount(
      _account(id: 'another', name: 'Another card', cardAliases: ['0007']),
    );

    final card = service.getAccountById('card');
    final initial = (await card.first)!;
    expect(initial.cardLastFour, '0042');
    expect(initial.cardAliases, ['0007', '9999', '0123']);
    expect((await service.getAccountById('another').first)?.cardAliases, [
      '0007',
    ]);

    await service.updateAccount(initial.copyWith(iniValue: 200));
    expect((await card.first)?.cardAliases, initial.cardAliases);

    final reordered = card.firstWhere(
      (account) => account?.cardAliases.contains('9999') == false,
    );
    await service.updateAccount(_account(cardAliases: ['0123', '0007']));
    expect((await reordered)?.cardAliases, ['0123', '0007']);

    await service.updateAccount(_account());
    expect((await card.first)?.cardAliases, isEmpty);
  });

  test(
    'rejects invalid and duplicate endings and preserves saved options',
    () async {
      await service.insertAccount(_account(cardAliases: ['0007']));

      for (final aliases in [
        ['042'],
        ['１２３４'],
        ['1234\u0000'],
        ['0042'],
        ['0007', '0007'],
      ]) {
        await expectLater(
          service.updateAccount(
            _account(name: 'New name', cardAliases: aliases),
          ),
          throwsFormatException,
        );
      }

      final card = (await service.getAccountById('card').first)!;
      expect(card.name, 'Card');
      expect(card.cardLastFour, '0042');
      expect(card.cardAliases, ['0007']);
    },
  );

  test(
    'an alias write failure rolls back the account, primary, and alias edits',
    () async {
      await service.insertAccount(_account(cardAliases: ['0007', '0123']));
      await db.customStatement('''
      CREATE TRIGGER reject_test_alias
      BEFORE INSERT ON ferux_card_aliases
      WHEN NEW.card_last_four = '9999'
      BEGIN SELECT RAISE(ABORT, 'alias write failed'); END
    ''');

      await expectLater(
        service.updateAccount(
          _account(
            name: 'New name',
            cardLastFour: '1234',
            cardAliases: ['5678', '9999'],
          ),
        ),
        throwsException,
      );

      final card = (await service.getAccountById('card').first)!;
      expect(card.name, 'Card');
      expect(card.cardLastFour, '0042');
      expect(card.cardAliases, ['0007', '0123']);
    },
  );

  test(
    'clears aliases when card metadata is removed with foreign keys off',
    () async {
      await db.customStatement('PRAGMA foreign_keys = OFF');
      await service.insertAccount(_account(cardAliases: ['0007']));
      await service.updateAccount(_account(isCard: false, cardLastFour: null));

      expect(
        (await service.getAccountById('card').first)?.cardAliases,
        isEmpty,
      );
      expect(
        await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
        isEmpty,
      );

      await service.updateAccount(_account(cardAliases: ['0007']));
      final account = (await service.getAccountById('card').first)!;
      await service.updateAccount(
        account.copyWith(type: AccountType.investment),
      );
      expect(
        (await service.getAccountById('card').first)?.cardAliases,
        isEmpty,
      );
      expect(
        await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
        isEmpty,
      );
    },
  );

  test('deletes orphaned aliases with foreign keys off', () async {
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await service.insertAccount(_account(cardAliases: ['0007']));
    await db.customStatement(
      "INSERT INTO ferux_card_aliases VALUES ('missing', 0, '0123')",
    );

    await service.deleteAccount('card');

    expect(
      await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
      isEmpty,
    );
  });

  test('cards can be created and edited without a card ending', () async {
    await service.insertAccount(_account(cardLastFour: null));

    final card = service.getAccountById('card');
    final withoutDigits = (await card.first)!;
    expect(withoutDigits.isCard, isTrue);
    expect(withoutDigits.formType, AccountFormType.card);
    expect(withoutDigits.cardLastFour, isNull);
    expect(withoutDigits.label(), 'Card · ••••');
    expect(await service.watchAvailableAccountIds().first, ['card']);

    await service.updateAccount(_account(cardLastFour: '7146'));
    expect((await card.first)?.label(), 'Card · 7146');

    await service.updateAccount(_account(cardLastFour: null));
    expect((await card.first)?.label(), 'Card · ••••');
    final metadata = await db
        .customSelect('SELECT card_last_four FROM ferux_accounts')
        .getSingle();
    expect(metadata.readNullable<String>('card_last_four'), isNull);

    await service.updateAccount(_account(isCard: false, cardLastFour: null));
    final cashAccount = (await card.first)!;
    expect(cashAccount.formType, AccountFormType.money);
    expect(cashAccount.label(), 'Card');
  });

  test(
    'deleting an account clears its extension and cascaded receipts',
    () async {
      await service.insertAccount(_account(cardAliases: ['0007']));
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
        await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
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
    final migrationHistory = db
        .customSelect('SELECT version FROM ferux_migrations ORDER BY version')
        .map((row) => row.read<int>('version'));
    final versionsBeforeReset = await migrationHistory.get();

    await db.customStatement('PRAGMA foreign_keys = OFF');
    await service.insertAccount(
      _account(includeInAvailable: false, cardAliases: ['0007']),
    );
    await db.customStatement(
      "INSERT INTO ferux_settings VALUES ('vacationTagId', 'tag-1')",
    );

    await db.transaction(() async {
      await db.delete(db.accounts).go();
      await clearFeruxData(db);
    });

    await service.insertAccount(_account(isCard: false, cardLastFour: null));
    final recreated = (await service.getAccountById('card').first)!;
    expect(recreated.isCard, isFalse);
    expect(recreated.cardLastFour, isNull);
    expect(recreated.cardAliases, isEmpty);
    expect(recreated.includeInAvailable, isTrue);
    expect(
      await db.customSelect('SELECT * FROM ferux_settings').get(),
      isEmpty,
    );
    expect(
      await db.customSelect('SELECT * FROM ferux_card_aliases').get(),
      isEmpty,
    );
    expect(await migrationHistory.get(), versionsBeforeReset);
  });
}

Account _account({
  String id = 'card',
  String? group,
  String name = 'Card',
  bool isCard = true,
  String? cardLastFour = '0042',
  List<String> cardAliases = const [],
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
  isCard: isCard,
  cardLastFour: cardLastFour,
  cardAliases: cardAliases,
  includeInAvailable: includeInAvailable,
);
