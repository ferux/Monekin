import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/account_group.dart';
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
  groupName: 'Bank',
  iniValue: 0,
  date: DateTime(2026),
  type: AccountType.money,
  displayOrder: 0,
  iconId: 'wallet',
  color: '#318a67',
  currency: _currency,
  includeInAvailable: includeInAvailable,
);

double _contrastRatio(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  return (max(firstLuminance, secondLuminance) + 0.05) /
      (min(firstLuminance, secondLuminance) + 0.05);
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'excluded accounts retain readable labels and icons in $brightness',
      (tester) async {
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
        final excludedText = accountNameStyle(context, excluded)!.color!;
        final contrast = _contrastRatio(excludedText, scheme.surface);
        expect(contrast, greaterThanOrEqualTo(4.5));
        expect(
          contrast,
          lessThan(_contrastRatio(scheme.onSurface, scheme.surface)),
        );

        final availableIcon = available.displayIcon(context);
        final excludedIcon = excluded.displayIcon(context);
        expect(excludedIcon.mainColor, scheme.onSurfaceVariant);
        expect(excludedIcon.secondaryColor, scheme.surfaceContainerHigh);
        expect(
          _contrastRatio(excludedIcon.mainColor, excludedIcon.secondaryColor!),
          greaterThanOrEqualTo(3),
        );

        final mixedGroupIcon = accountGroupIcon(context, [excluded, available]);
        expect(mixedGroupIcon.mainColor, availableIcon.mainColor);
        expect(mixedGroupIcon.secondaryColor, availableIcon.secondaryColor);
      },
    );
  }
}
