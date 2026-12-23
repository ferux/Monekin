import 'package:monekin/core/models/currency/currency.dart';

class PurchaseReceipt {
  const PurchaseReceipt({
    required this.amount,
    required this.currency,
    required this.estimatedCharge,
  });

  final double amount;
  final Currency currency;
  final bool estimatedCharge;
}
