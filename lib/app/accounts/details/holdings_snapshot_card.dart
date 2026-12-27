import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:monekin/app/accounts/details/account_snapshots.dart';
import 'package:monekin/app/securities/security_details_page.dart';
import 'package:monekin/app/securities/widgets/security_avatar.dart';
import 'package:monekin/core/database/services/account/holding_service.dart';
import 'package:monekin/core/database/services/currency/currency_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/asset/holding.dart';
import 'package:monekin/core/models/currency/currency.dart';
import 'package:monekin/core/presentation/widgets/card_with_header.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/ui_number_formatter.dart';
import 'package:monekin/core/presentation/widgets/trailing_value.dart';
import 'package:monekin/core/presentation/widgets/trending_value.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

/// A card that lists the positions of an investment account tracked in
/// [AccountTrackingMode.holdings]. Positions come from the portfolio snapshot in
/// effect (the most recent snapshot on or before today); the whole portfolio is
/// edited at once as a snapshot, not as individual buy/sell trades.
class HoldingsSnapshotCard extends StatelessWidget {
  const HoldingsSnapshotCard({super.key, required this.account});

  final Account account;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);

    return StreamBuilder<List<AccountSnapshotWithPositions>>(
      stream: HoldingService.instance.getAccountSnapshots(account.id),
      builder: (context, snapshot) {
        final snapshots = snapshot.data ?? [];
        final now = DateTime.now();

        final current = snapshots
            .cast<AccountSnapshotWithPositions?>()
            .firstWhere((s) => !s!.date.isAfter(now), orElse: () => null);

        final positions = current?.positions ?? [];

        return Column(
          children: [
            const SizedBox(height: 16),
            CardWithHeader(
              title: t.assets.holdings.title,
              headerAction: CardHeaderAction(
                text: t.ferux_portfolio.edit_positions,
                icon: const Icon(Icons.edit_rounded, size: 15),
                onTap: () => showPortfolioSnapshotEditor(
                  context,
                  account: account,
                  prefillPositions: current?.positions,
                ),
              ),
              bodyPadding: const EdgeInsets.symmetric(vertical: 4),
              footer: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (positions.isNotEmpty)
                      _RefreshPrices(
                        key: ValueKey(account.id),
                        accountId: account.id,
                      ),
                    TextButton.icon(
                      label: Text(
                        '${t.assets.holdings.snapshots.history_title} · ${snapshots.length}',
                      ),
                      icon: const Icon(Icons.history_rounded),
                      onPressed: () => RouteUtils.pushRoute(
                        AccountSnapshotsPage(account: account),
                      ),
                    ),
                  ],
                ),
              ),
              body: Column(
                children: [
                  if (current != null)
                    _CurrentSnapshotBanner(snapshot: current, account: account)
                  else
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        t.assets.holdings.empty,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (positions.isNotEmpty)
                    ...positions.map(
                      (p) => _PositionTile(account: account, position: p),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RefreshPrices extends StatefulWidget {
  const _RefreshPrices({super.key, required this.accountId});
  final String accountId;

  @override
  State<_RefreshPrices> createState() => _RefreshPricesState();
}

class _RefreshPricesState extends State<_RefreshPrices> {
  bool loading = false;
  String? failure;

  Future<void> _refresh() async {
    if (loading) return;
    final t = Translations.of(context).ferux_portfolio;
    setState(() {
      loading = true;
      failure = null;
    });

    try {
      await HoldingService.instance.refreshPortfolio(widget.accountId);
      if (mounted) MonekinSnackbar.success(SnackbarParams(t.saved));
    } on MissingPortfolioPrices catch (error) {
      failure = t.missing(names: error.instruments.join(', '));
    } on PortfolioChanged {
      failure = t.changed;
    } on SnapshotCurrencyMismatch {
      failure = t.currency_mismatch;
    } catch (_) {
      failure = t.failed;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (failure != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(
                failure!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        FilledButton.icon(
          onPressed: loading ? null : _refresh,
          icon: loading
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
          label: Text(
            loading
                ? t.ferux_portfolio.loading
                : failure != null
                ? t.ui_actions.retry
                : t.ferux_portfolio.refresh,
          ),
        ),
      ],
    );
  }
}

class _CurrentSnapshotBanner extends StatelessWidget {
  const _CurrentSnapshotBanner({required this.snapshot, required this.account});

  final AccountSnapshotWithPositions snapshot;
  final Account account;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final theme = Theme.of(context);

    final cash = UINumberFormatter.currency(
      amountToConvert: snapshot.cash,
      currency: snapshot.displayCurrency(account.currency),
    ).getFormattedAmount();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.history_toggle_off_rounded,
            size: 20,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${t.assets.holdings.snapshots.current.toUpperCase()} · '
                  '${DateFormat.yMMMd().add_Hms().format(snapshot.date)}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                BlurBasedOnPrivateMode(
                  child: Text(
                    '${snapshot.isEmpty ? t.assets.holdings.snapshots.empty_portfolio : t.assets.holdings.snapshots.positions_count(n: snapshot.positionsCount)}'
                    ' · ${t.assets.holdings.snapshots.cash_label}: $cash',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                if (snapshot.savedValue case final total?)
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    children: [
                      Text(
                        t.ferux_portfolio.saved_value,
                        style: theme.textTheme.bodySmall,
                      ),
                      CurrencyDisplayer(
                        amountToConvert: total,
                        currency: snapshot.displayCurrency(account.currency),
                        integerStyle: theme.textTheme.titleMedium!,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PositionTile extends StatelessWidget {
  const _PositionTile({required this.account, required this.position});

  final Account account;
  final SnapshotPosition position;

  @override
  Widget build(BuildContext context) {
    final security = position.security;

    final marketValue = position.quantity * (security.currentPrice ?? 0);
    final costBasis = position.cost;
    final pnlPct = costBasis == 0 ? 0.0 : (marketValue - costBasis) / costBasis;

    return StreamBuilder<Currency?>(
      stream: CurrencyService.instance.getCurrencyByCode(security.currencyId),
      builder: (context, currencySnap) {
        final currency = currencySnap.data;

        String priceText(double value) => currency == null
            ? '${UINumberFormatter.decimal(amountToConvert: value).getFormattedAmount()} ${security.currencyId}'
            : UINumberFormatter.currency(
                amountToConvert: value,
                currency: currency,
              ).getFormattedAmount();

        final unitPrice = security.currentPrice;
        final quantity = UINumberFormatter.decimal(
          amountToConvert: position.quantity,
        ).getFormattedAmount();
        final current = unitPrice == null ? '—' : priceText(unitPrice);
        final average = priceText(position.avgCostPrice);

        return ListTile(
          leading: SecurityAvatar(security: security),
          title: Text(
            security.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: BlurBasedOnPrivateMode(
            child: Text(
              '$quantity × $current\n${Translations.of(context).assets.holdings.avg_cost} $average',
            ),
          ),
          isThreeLine: true,
          trailing: TrailingValue(
            amount: marketValue,
            currency: currency,
            secondary: TrendingValue(
              percentage: pnlPct,
              dataTypes: const [TrendingValueDataType.percentage],
              fontSize: 12,
            ),
          ),
          onTap: () =>
              RouteUtils.pushRoute(SecurityDetailsPage(security: security)),
        );
      },
    );
  }
}
