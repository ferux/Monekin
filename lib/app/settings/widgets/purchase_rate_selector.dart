import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/widgets/purchase_rate.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/models/transaction/purchase_receipt.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/expanding_segmented_tabs.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class PurchaseRateSelector extends StatelessWidget {
  const PurchaseRateSelector({super.key});

  static final _example = PurchaseReceipt(
    amount: 10,
    currency: Currency(code: 'EUR', name: 'EUR', symbol: '€'),
    estimatedCharge: false,
  );

  @override
  Widget build(BuildContext context) {
    final settings = UserSettingService.instance;
    final t = Translations.of(context).ferux_fx;

    return ValueListenableBuilder(
      valueListenable: settings.purchaseRateDirection,
      builder: (context, direction, _) {
        final example = PurchaseRate.format(
          context,
          receipt: _example,
          charge: 11,
          accountCode: 'USD',
          direction: direction,
        );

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
              child: ExpandingSegmentedTabs<PurchaseRateDirection>(
                selected: direction,
                height: 56,
                items: [
                  SegmentedTabItem(
                    value: PurchaseRateDirection.direct,
                    icon: Icons.arrow_forward_rounded,
                    label: t.direct,
                  ),
                  SegmentedTabItem(
                    value: PurchaseRateDirection.indirect,
                    icon: Icons.arrow_back_rounded,
                    label: t.indirect,
                  ),
                ],
                onSelected: (value) async {
                  try {
                    await settings.setPurchaseRateDirection(value);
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
