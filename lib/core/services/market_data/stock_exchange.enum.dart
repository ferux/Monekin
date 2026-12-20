import 'package:monekin/core/services/market_data/market_data_provider.dart';

/// Yahoo exchange codes and ticker suffixes differ. The suffix selects a
/// listing, while the exchange code tells us which venue actually replied.
enum StockExchange {
  all('', {}),
  moex('.ME', {'MISX', 'MCX'}),
  nasdaq('', {'NMS', 'NGM', 'NCM'}),
  nyse('', {'NYQ', 'ASE', 'PCX'}),
  london('.L', {'LSE'}),
  xetra('.DE', {'GER'}),
  frankfurt('.F', {'FRA'}),
  paris('.PA', {'PAR'}),
  amsterdam('.AS', {'AMS'}),
  milan('.MI', {'MIL'}),
  madrid('.MC', {'MCE'}),
  zurich('.SW', {'EBS'}),
  stockholm('.ST', {'STO'}),
  copenhagen('.CO', {'CPH'}),
  warsaw('.WA', {'WSE'}),
  tokyo('.T', {'JPX', 'TYO'}),
  hongKong('.HK', {'HKG'}),
  shanghai('.SS', {'SHH'}),
  shenzhen('.SZ', {'SHZ'}),
  korea('.KS', {'KSC'}),
  taiwan('.TW', {'TAI'}),
  india('.NS', {'NSI'}),
  singapore('.SI', {'SES'});

  const StockExchange(this.suffix, this.codes);

  final String suffix;
  final Set<String> codes;

  bool accepts(MarketSearchResult result) {
    if (this == all) return true;
    final code = result.exchange?.toUpperCase();
    if (codes.contains(code)) return true;
    return suffix.isNotEmpty && result.symbol.toUpperCase().endsWith(suffix);
  }

  /// A candidate must still be confirmed by the upstream service.
  String? tickerFor(String query) {
    var symbol = query.trim().toUpperCase();
    if (!RegExp(r'^[A-Z0-9][A-Z0-9.-]{0,18}$').hasMatch(symbol)) return null;
    if (symbol.endsWith('.') || symbol.endsWith('-')) return null;
    if (this == all || this == nasdaq || this == nyse) {
      if (RegExp(r'^[A-Z]{1,5}\.[AB]$').hasMatch(symbol)) {
        return symbol.replaceAll('.', '-');
      }
      return symbol;
    }

    if (symbol.endsWith(suffix)) {
      symbol = symbol.substring(0, symbol.length - suffix.length);
    }
    if (symbol.contains('.') || symbol.isEmpty) return null;
    if (RegExp(r'^\d+$').hasMatch(symbol)) {
      if (this == hongKong) symbol = symbol.padLeft(4, '0');
      if (this == korea || this == shanghai || this == shenzhen) {
        symbol = symbol.padLeft(6, '0');
      }
    }
    return '$symbol$suffix';
  }
}
