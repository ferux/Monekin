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
    InsufficientUnitsException() => t.assets.holdings.not_enough_units,
    SnapshotTradePostingException() => t.transaction.list.snapshot_trade,
    FutureTradeException() => t.transaction.list.future_trade(
      action: t.transaction.next_payments.accept_today,
    ),
    MissingTransactionException() => t.transaction.list.transaction_missing,
    StalePaymentException() => t.transaction.list.stale_payment,
    RecurringTradeRateException() => t.ferux_fx.recurring_trade_rate_missing,
    InvalidTransactionCategoryException() =>
      t.transaction.list.category_unavailable,
    SavingsAccountException() => t.ferux_links.savings_transfer_only,
    LinkedRecurrenceException() => t.ferux_links.unlink_before_repeat,
    _ => fallback ?? t.transaction.list.write_failed,
  };
  return SnackbarParams(message);
}
