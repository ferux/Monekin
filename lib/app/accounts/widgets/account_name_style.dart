import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/models/account/account.dart';

TextStyle? accountNameStyle(BuildContext context, Account account) {
  if (account.includeInAvailable) return null;

  final colors = Theme.of(context).colorScheme;
  final dimAmount = colors.brightness == Brightness.dark ? 0.4 : 0.34;

  return TextStyle(
    color: Color.lerp(colors.onSurface, colors.surface, dimAmount),
  );
}
