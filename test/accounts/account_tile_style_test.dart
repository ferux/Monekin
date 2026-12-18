import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/account_tile_style.dart';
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
  currency: _currency,
  includeInAvailable: includeInAvailable,
);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'exclusion colors individual and whole group tiles in $brightness',
      (tester) async {
        final scheme = ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: brightness,
        );
        final available = _account('available', includeInAvailable: true);
        final excluded = _account('excluded', includeInAvailable: false);
        final otherExcluded = _account('other', includeInAvailable: false);
        const body = SizedBox.shrink();

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(colorScheme: scheme),
            home: body,
          ),
        );
        final context = tester.element(find.byWidget(body));

        expect(excludedAccountsTileColor(context, [available]), isNull);
        expect(
          excludedAccountsTileColor(context, [available, excluded]),
          isNull,
        );
        expect(
          excludedAccountsTileColor(context, [excluded]),
          scheme.surfaceContainerHighest,
        );
        expect(
          excludedAccountsTileColor(context, [excluded, otherExcluded]),
          scheme.surfaceContainerHighest,
        );
        final icon = excluded.displayIcon(context);
        expect(icon.mainColor, scheme.onSurfaceVariant);
        expect(icon.secondaryColor, scheme.surfaceContainerHigh);
      },
    );
  }
}
