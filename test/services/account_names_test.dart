import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/account/account.dart';

const _usd = CurrencyInDB(
  code: 'USD',
  symbol: r'$',
  name: 'US Dollar',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

Account _account(String id, String? group, String name, {String? card}) =>
    Account(
      id: id,
      groupName: group,
      name: name,
      iniValue: 0,
      date: DateTime(2026),
      type: AccountType.money,
      displayOrder: 0,
      iconId: 'wallet',
      currency: _usd,
      isCard: card != null,
      cardLastFour: card,
    );

void main() {
  test('strips one exact prefix and preserves dots and legacy names', () {
    final grouped = _account('first', 'Bank.A', 'Bank.A.Bank.A.Main');
    final legacy = _account('second', 'Bank.A', 'Main.Plus');

    expect(grouped.shortName, 'Bank.A.Main');
    expect(grouped.fullName, grouped.name);
    expect(legacy.shortName, 'Main.Plus');
    expect(legacy.fullName, 'Bank.A.Main.Plus');
    expect(_account('third', 'Bank.A', 'bank.a.Main').shortName, 'bank.a.Main');
    expect(
      buildGroupedAccountName(grouped.shortName, 'Bank B'),
      'Bank B.Bank.A.Main',
    );
  });

  test(
    'checks group duplicates and full-name collisions without changing IDs',
    () {
      final legacy = _account('first', 'Bank A', 'Main');
      final renamedLegacy = _account('first', 'Bank A', 'Bank A.Main');
      final duplicate = _account('second', 'Bank A', 'Bank A.MAIN');
      final otherGroup = _account('third', 'Bank B', 'Bank B.Main');

      expect(legacy.conflictsWithName(renamedLegacy), isFalse);
      expect(legacy.conflictsWithName(duplicate), isTrue);
      expect(legacy.conflictsWithName(otherGroup), isFalse);
      expect(
        _account(
          'first',
          'A.B',
          'A.B.C',
        ).conflictsWithName(_account('second', 'A', 'A.B.C')),
        isTrue,
      );
    },
  );

  test('labels and searches cards by group, short name and four digits', () {
    final first = _account('first', 'Bank A', 'Bank A.Main', card: '0042');
    final second = _account('second', 'Bank B', 'Bank B.Main', card: '0042');

    expect(first.label(), 'Bank A · Main · 0042');
    expect(first.label(showGroup: false), 'Main · 0042');
    expect(first.formType, AccountFormType.card);
    expect(first.matchesSearch('bank a'), isTrue);
    expect(first.matchesSearch('main'), isTrue);
    expect(
      [first, second].where((a) => a.matchesSearch('0042')).map((a) => a.id),
      ['first', 'second'],
    );
  });
}
