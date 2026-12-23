import 'package:monekin/core/models/currency/currency.dart';

enum PurchaseRateDirection { direct, indirect }

class PurchaseReceipt {
  const PurchaseReceipt({
    required this.amount,
    required this.currency,
    required this.estimatedCharge,
  });

  final double amount;
  final Currency currency;
  final bool estimatedCharge;

  double? effectiveRate(
    double charge, {
    PurchaseRateDirection direction = PurchaseRateDirection.direct,
  }) {
    if (estimatedCharge ||
        !amount.isFinite ||
        amount <= 0 ||
        !charge.isFinite ||
        charge == 0) {
      return null;
    }

    final rate = switch (direction) {
      PurchaseRateDirection.direct => charge.abs() / amount,
      PurchaseRateDirection.indirect => amount / charge.abs(),
    };
    return rate.isFinite && rate > 0 ? rate : null;
  }
}
