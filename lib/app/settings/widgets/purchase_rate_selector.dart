import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/widgets/transaction_rate.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/transaction_exchange.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/expanding_segmented_tabs.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class PurchaseRateSelector extends StatelessWidget {
  const PurchaseRateSelector({super.key});

  static final _example = TransactionExchange.between(
    source: Currency(code: 'EUR', name: 'EUR', symbol: '€'),
    sent: 10,
    destination: Currency(code: 'USD', name: 'USD', symbol: r'$'),
    received: 11,
  )!;

  @override
  Widget build(BuildContext context) {
    final settings = UserSettingService.instance;
    final t = Translations.of(context).ferux_fx;

    return ValueListenableBuilder(
      valueListenable: settings.exchangeRateDirection,
      builder: (context, direction, _) {
        final example = TransactionRate.format(context, _example, direction);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              leading: const Icon(Icons.currency_exchange_rounded),
              title: Text(t.rate_direction),
              subtitle: Text(t.rate_example(rate: example)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ExpandingSegmentedTabs<ExchangeRateDirection>(
                selected: direction,
                height: 56,
                items: [
                  SegmentedTabItem(
                    value: ExchangeRateDirection.direct,
                    icon: Icons.arrow_forward_rounded,
                    label: t.direct,
                  ),
                  SegmentedTabItem(
                    value: ExchangeRateDirection.indirect,
                    icon: Icons.arrow_back_rounded,
                    label: t.indirect,
                  ),
                ],
                onSelected: (value) async {
                  try {
                    await settings.setExchangeRateDirection(value);
                  } catch (_) {
                    if (context.mounted) {
                      MonekinSnackbar.error(
                        SnackbarParams(t.direction_save_error),
                      );
                    }
                  }
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
