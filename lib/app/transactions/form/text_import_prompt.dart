import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/form/transaction_form.page.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

Future<void> pastePurchase(BuildContext context) async {
  final purchase = await showDialog<ParsedPurchase>(
    context: context,
    builder: (_) => const _PasteDialog(),
  );
  if (purchase != null && context.mounted) {
    purchaseBannerKey.currentState?.show(purchase);
  }
}

class _PasteDialog extends StatefulWidget {
  const _PasteDialog();

  @override
  State<_PasteDialog> createState() => _PasteDialogState();
}

class _PasteDialogState extends State<_PasteDialog> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _parse() async {
    if (_busy) return;
    if (_text.text.length > 2048) {
      setState(() => _error = t.ferux_text.test_text_too_long);
      return;
    }

    setState(() => _busy = true);
    try {
      final result = await TextImport.parse(_text.text);
      if (!mounted) return;
      if (result != null) {
        Navigator.pop(context, result);
        return;
      }
      _error = t.ferux_text.unrecognized;
    } on Exception {
      _error = t.ferux_text.parse_error;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(t.ferux_text.paste),
      content: TextField(
        controller: _text,
        autofocus: true,
        enabled: !_busy,
        minLines: 3,
        maxLines: 7,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autofillHints: null,
        decoration: InputDecoration(
          hintText: t.ferux_text.paste_hint,
          errorText: _error,
          errorMaxLines: 4,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.ui_actions.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _parse,
          child: Text(t.ferux_text.parse),
        ),
      ],
    );
  }
}

Future<void> openImportedExpense(
  BuildContext context,
  ParsedPurchase purchase,
) async {
  final currency = await CurrencyService.instance
      .getCurrencyByCode(purchase.currency)
      .first;
  final accounts = (await AccountService.instance.getAccounts().first)
      .where(
        (account) =>
            !account.isClosed &&
            !account.isSaving &&
            account.type == AccountType.money,
      )
      .toList();
  if (!context.mounted ||
      AppLockService.instance.isLocked.value ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    return;
  }

  if (currency == null ||
      (currency.decimalPlaces == 0 && purchase.amountMinor % 100 != 0) ||
      (currency.decimalPlaces == 1 && purchase.amountMinor % 10 != 0) ||
      purchase.amountMinor > 9007199254740991) {
    MonekinSnackbar.warning(SnackbarParams(t.ferux_text.currency_error));
    return;
  }

  if (accounts.isEmpty) {
    MonekinSnackbar.info(SnackbarParams(t.home.should_create_account_message));
    return;
  }

  final account = await selectPurchaseAccount(
    context,
    accounts,
    purchase.cardLastFour,
  );
  if (account == null || !context.mounted) return;

  await RouteUtils.showResponsiveForm(
    TransactionFormPage(
      mode: TransactionType.expense,
      expensePrefill: (
        account: account,
        amount: purchase.amountMinor / 100,
        merchant: purchase.merchant,
        currency: currency,
      ),
    ),
  );
}

Future<Account?> selectPurchaseAccount(
  BuildContext context,
  List<Account> accounts,
  String? ending,
) async {
  final matches = ending == null
      ? const <Account>[]
      : accounts.where((account) => account.matchesCardEnding(ending)).toList();
  if (matches.length == 1) return matches.single;

  final choices = matches.isEmpty ? accounts : matches;
  return RouteUtils.showResponsiveSheet<Account>(
    context: context,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(Translations.of(context).ferux_text.choose_account),
            subtitle: ending == null
                ? null
                : Text(
                    Translations.of(context).ferux_diagnostics
                        .card_ending(digits: ending),
                  ),
          ),
          for (final account in choices)
            ListTile(
              title: Text(account.label()),
              trailing: Text(account.currencyId),
              onTap: () => Navigator.pop(context, account),
            ),
        ],
      ),
    ),
  );
}
