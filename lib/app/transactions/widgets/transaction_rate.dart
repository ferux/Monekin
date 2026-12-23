import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/transaction/transaction_exchange.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';

class ConversionAmount extends StatelessWidget {
  const ConversionAmount(this.amount, this.currency, {super.key});

  final double amount;
  final CurrencyInDB currency;

  @override
  Widget build(BuildContext context) {
    final formatter = NumberFormat.decimalPatternDigits(
      locale: Localizations.localeOf(context).toString(),
      decimalDigits: currency.decimalPlaces,
    );
    return BlurBasedOnPrivateMode(
      child: Text('${formatter.format(amount)}\u00a0${currency.code}'),
    );
  }
}

class TransactionRate extends StatelessWidget {
  const TransactionRate(this.exchange, {super.key});

  final TransactionExchange exchange;

  static String format(
    BuildContext context,
    TransactionExchange exchange,
    ExchangeRateDirection direction,
  ) {
    final (:base, :rate, :quote) = exchange.quote(direction);
    final formatter =
        NumberFormat.decimalPattern(Localizations.localeOf(context).toString())
          ..minimumFractionDigits = 2
          ..maximumFractionDigits = 6;
    final value = rate < 0.000001
        ? rate.toStringAsPrecision(5)
        : formatter.format(rate);

    return '1 $base = $value $quote';
  }

  @override
  Widget build(BuildContext context) {
    return BlurBasedOnPrivateMode(
      child: ValueListenableBuilder(
        valueListenable: UserSettingService.instance.exchangeRateDirection,
        builder: (context, direction, _) => Text(
          format(context, exchange, direction),
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}
