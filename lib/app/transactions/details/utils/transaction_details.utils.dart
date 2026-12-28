import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/services/account/security_service.dart';
import 'package:monekin/core/database/services/exchange-rate/exchange_rate_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/helpers/transaction_write_error.dart';
import 'package:monekin/core/presentation/widgets/confirm_dialog.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/ui_number_formatter.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/core/utils/list_tile_action_item.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

export 'package:monekin/core/database/services/transaction/transaction_service.dart'
    show buildAcceptedTransaction;

List<ListTileActionItem> getPayActions(
  BuildContext context,
  MoneyTransaction transaction,
) {
  final t = Translations.of(context);

  return [
    ListTileActionItem(
      label: t.transaction.next_payments.accept_in_required_date(
        date: DateFormat.yMd().format(transaction.date),
      ),
      icon: Icons.today_rounded,
      onClick: transaction.date.compareTo(DateTime.now()) < 0
          ? () => _payTransaction(
              context,
              transaction,
              datetime: transaction.date,
            )
          : null,
    ),
    ListTileActionItem(
      label: t.transaction.next_payments.accept_today,
      icon: Icons.event_available_rounded,
      onClick: () =>
          _payTransaction(context, transaction, datetime: DateTime.now()),
    ),
  ];
}

Future<void> _payTransaction(
  BuildContext context,
  MoneyTransaction transaction, {
  required DateTime datetime,
}) async {
  final security = transaction.securityID == null
      ? null
      : await SecurityService.instance
            .getSecurityById(transaction.securityID!)
            .first;

  double? securityPrice;
  double securityToAccountRate = 1;

  if (security != null && transaction.recurrentInfo.isRecurrent) {
    securityPrice = await SecurityService.instance.getPriceAtDate(
      security.id,
      datetime,
    );
    if (securityPrice > 0) {
      final rate = await ExchangeRateService.instance.findExchangeRate(
        fromCurrency: security.currencyId,
        toCurrency: transaction.account.currencyId,
        date: datetime,
      );
      if (!context.mounted) return;
      if (rate == null) {
        MonekinSnackbar.warning(
          SnackbarParams(t.ferux_fx.recurring_trade_rate_missing),
        );
        return;
      }
      securityToAccountRate = rate;
    }
  }

  final transactionToPost = buildAcceptedTransaction(
    transaction,
    datetime: datetime,
    securityPrice: securityPrice,
    securityToAccountRate: securityToAccountRate,
  );

  if (!context.mounted) return;

  final payConfirmed = await confirmDialog(
    context,
    dialogTitle: t.transaction.next_payments.accept_dialog_title,
    contentParagraphs: [
      Text(
        transaction.recurrentInfo.isRecurrent
            ? t.transaction.next_payments.accept_dialog_msg(
                date: DateFormat.yMMMd().format(datetime),
              )
            : t.transaction.next_payments.accept_dialog_msg_single,
      ),
      if (securityPrice != null && securityPrice > 0)
        Text(
          t.transaction.next_payments.accept_dialog_trade(
            quantity: UINumberFormatter.decimal(
              amountToConvert: transactionToPost.quantity!.abs(),
              decimalDigits: 4,
            ).getFormattedAmount(),
            security: security!.name,
            price: UINumberFormatter.decimal(
              amountToConvert: transactionToPost.pricePerUnit!,
            ).getFormattedAmount(),
            currency: security.currencyId,
          ),
        ),
    ],
  );

  if (payConfirmed != true) {
    return;
  }

  try {
    await TransactionService.instance.acceptPayment(
      transaction,
      datetime: datetime,
      securityPrice: securityPrice,
      securityToAccountRate: securityToAccountRate,
    );
  } catch (error) {
    MonekinSnackbar.error(transactionWriteError(t, error));
    return;
  }

  if (transaction.recurrentInfo.isNoRecurrent) {
    MonekinSnackbar.success(SnackbarParams(t.transaction.edit_success));
    return;
  }

  if (transaction.isOnLastPayment) {
    MonekinSnackbar.success(
      SnackbarParams(
        '${t.transaction.new_success}. ${t.transaction.next_payments.recurrent_rule_finished}',
      ),
    );
    RouteUtils.popRoute();
    return;
  }

  MonekinSnackbar.success(SnackbarParams(t.transaction.new_success));
}
