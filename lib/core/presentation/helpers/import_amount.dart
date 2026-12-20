import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

/// Import parsers express all supported amounts in hundredths. Keep the
/// integral and fractional parts separate to avoid rounding large amounts.
String formatImportAmount(Locale locale, int minor, String currency) {
  final name = locale.toString();
  final whole = NumberFormat.decimalPattern(name);
  final fraction = NumberFormat('00', name).format(minor % 100);
  return '${whole.format(minor ~/ 100)}${whole.symbols.DECIMAL_SEP}$fraction $currency';
}
