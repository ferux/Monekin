import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

SnackbarParams transactionWriteError(
  Translations t,
  Object error, {
  String? fallback,
}) {
  final message = switch (error) {
    FutureTradeException() => t.transaction.list.future_trade(
      action: t.transaction.next_payments.accept_today,
    ),
    MissingTransactionException() => t.transaction.list.transaction_missing,
    SavingsAccountException() => t.ferux_links.savings_transfer_only,
    LinkedRecurrenceException() => t.ferux_links.unlink_before_repeat,
    _ => fallback,
  };
  return message == null
      ? SnackbarParams.fromError(error)
      : SnackbarParams(message);
}
