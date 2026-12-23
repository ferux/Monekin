import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';

class PurchaseAmount extends StatelessWidget {
  const PurchaseAmount(this.receipt, {super.key, this.style});
  final PurchaseReceipt receipt;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final formatter = NumberFormat.decimalPatternDigits(
      locale: Localizations.localeOf(context).toString(),
      decimalDigits: receipt.currency.decimalPlaces,
    );
    return BlurBasedOnPrivateMode(
      child: Text(
        '${formatter.format(receipt.amount)}\u00a0${receipt.currency.code}',
        style: style,
      ),
    );
  }
}

class PurchaseRate extends StatelessWidget {
  const PurchaseRate(this.transaction, {super.key});

  final MoneyTransaction transaction;

  static String format(
    BuildContext context, {
    required PurchaseReceipt receipt,
    required double charge,
    required String accountCode,
    required PurchaseRateDirection direction,
  }) {
    final rate = receipt.effectiveRate(charge, direction: direction);
    if (rate == null) return '';

    final formatter =
        NumberFormat.decimalPattern(Localizations.localeOf(context).toString())
          ..minimumFractionDigits = 2
          ..maximumFractionDigits = 6;
    final value = rate < 0.000001
        ? rate.toStringAsPrecision(5)
        : formatter.format(rate);
    final purchaseCode = receipt.currency.code;

    return switch (direction) {
      PurchaseRateDirection.direct => '1 $purchaseCode = $value $accountCode',
      PurchaseRateDirection.indirect => '1 $accountCode = $value $purchaseCode',
    };
  }

  @override
  Widget build(BuildContext context) {
    final receipt = transaction.purchaseReceipt;
    if (receipt == null || receipt.estimatedCharge) {
      return const SizedBox.shrink();
    }

    return BlurBasedOnPrivateMode(
      child: ValueListenableBuilder(
        valueListenable: UserSettingService.instance.purchaseRateDirection,
        builder: (context, direction, _) => Text(
          format(
            context,
            receipt: receipt,
            charge: transaction.value,
            accountCode: transaction.account.currency.code,
            direction: direction,
          ),
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}
