import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/models/account/account.dart';

Color? excludedAccountsTileColor(
  BuildContext context,
  Iterable<Account> accounts,
) {
  if (accounts.isEmpty ||
      accounts.any((account) => account.includeInAvailable)) {
    return null;
  }

  return Theme.of(context).colorScheme.surfaceContainerHighest;
}
