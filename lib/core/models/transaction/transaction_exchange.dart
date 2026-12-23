import 'package:monekin/core/database/app_db.dart';

enum ExchangeRateDirection { direct, indirect }

/// Direct quotes one unit of the receipt or outgoing transfer in the
/// account or receiving currency respectively. Both amounts stay unrounded.
class TransactionExchange {
  const TransactionExchange._(
    this.source,
    this.sent,
    this.destination,
    this.received,
  );

  final CurrencyInDB source;
  final double sent;
  final CurrencyInDB destination;
  final double received;

  static TransactionExchange? between({
    required CurrencyInDB source,
    required double sent,
    required CurrencyInDB destination,
    required double? received,
  }) {
    if (source.code == destination.code ||
        !sent.isFinite ||
        sent <= 0 ||
        received == null ||
        !received.isFinite ||
        received <= 0) {
      return null;
    }
    if (!(received / sent).isFinite || !(sent / received).isFinite) return null;

    return TransactionExchange._(source, sent, destination, received);
  }

  ({String base, double rate, String quote}) quote(
    ExchangeRateDirection direction,
  ) => switch (direction) {
    ExchangeRateDirection.direct => (
      base: source.code,
      rate: received / sent,
      quote: destination.code,
    ),
    ExchangeRateDirection.indirect => (
      base: destination.code,
      rate: sent / received,
      quote: source.code,
    ),
  };
}
