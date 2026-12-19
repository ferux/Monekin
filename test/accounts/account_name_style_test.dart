import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/account_name_style.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/account/account.dart';

const _currency = CurrencyInDB(
  code: 'EUR',
  symbol: '€',
  name: 'Euro',
  decimalPlaces: 2,
  isDefault: true,
  type: 0,
);

Account _account(String id, {required bool includeInAvailable}) => Account(
  id: id,
  name: id,
  iniValue: 0,
  date: DateTime(2026),
  type: AccountType.money,
  displayOrder: 0,
  iconId: 'wallet',
  color: '#318a67',
  currency: _currency,
  includeInAvailable: includeInAvailable,
);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('exclusion softly dims the account label in $brightness', (
      tester,
    ) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.blue,
        brightness: brightness,
      );
      final available = _account('available', includeInAvailable: true);
      final excluded = _account('excluded', includeInAvailable: false);
      const body = SizedBox.shrink();

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: body,
        ),
      );
      final context = tester.element(find.byWidget(body));

      expect(accountNameStyle(context, available), isNull);
      expect(
        accountNameStyle(context, excluded),
        TextStyle(color: Color.lerp(scheme.onSurface, scheme.surface, 0.2)),
      );

      final availableIcon = available.displayIcon(context);
      final excludedIcon = excluded.displayIcon(context);
      expect(excludedIcon.mainColor, availableIcon.mainColor);
      expect(excludedIcon.secondaryColor, availableIcon.secondaryColor);
    });
  }
}
