import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/details/transaction_details.page.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class GroupTotal extends StatelessWidget {
  const GroupTotal(this.group, {super.key, this.showDays = true});
  final TransactionGroup group;
  final bool showDays;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).ferux_links;
    final theme = Theme.of(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      children: [
        Text(
          [
            t.group_total,
            if (showDays && group.days > 1) t.days(count: group.days),
          ].join(' · '),
          style: theme.textTheme.labelMedium,
        ),
        BlurBasedOnPrivateMode(
          child: Wrap(
            spacing: 6,
            children: [
              if (group.estimated) const Text('≈'),
              for (final entry in group.totals.entries)
                CurrencyDisplayer(
                  followPrivateMode: false,
                  currency: group.totals.length == 1
                      ? entry.key
                      : entry.key.copyWith(symbol: entry.key.code),
                  amountToConvert: entry.value,
                  integerStyle: theme.textTheme.labelLarge!.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class LinkedLedgerRow extends StatelessWidget {
  const LinkedLedgerRow({
    super.key,
    required this.row,
    required this.tile,
    required this.collapsed,
    required this.toggle,
    this.filtered = false,
  });

  final TransactionRow row;
  final Widget Function(MoneyTransaction) tile;
  final bool collapsed;
  final VoidCallback toggle;
  final bool filtered;

  Widget _reference(
    BuildContext context,
    MoneyTransaction target,
    String label,
  ) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 56),
      child: TextButton.icon(
        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        onPressed: () => RouteUtils.pushRoute(
          TransactionDetailsPage(transaction: target, heroTag: null),
        ),
        icon: const Icon(Icons.link_rounded, size: 18),
        label: Text(label),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final group = row.group;
    final parent = row.parent;
    if (group == null && parent == null) return tile(row.transaction);

    final t = Translations.of(context).ferux_links;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tile(row.transaction),
        if (parent != null)
          _reference(
            context,
            parent,
            t.linked_to_name(name: parent.displayName(context)),
          ),
        if (group != null) ...[
          Semantics(
            button: true,
            expanded: !collapsed,
            child: InkWell(
              onTap: toggle,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsetsDirectional.only(start: 24, end: 24),
                child: Row(
                  children: [
                    Icon(
                      collapsed ? Icons.expand_more : Icons.expand_less,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Text(
                            [
                              t.linked_count(count: group.children.length),
                              if (group.days > 1) t.days(count: group.days),
                              if (filtered &&
                                  group.children.length >
                                      group.nestedIds.length)
                                t.all_linked,
                            ].join(' · '),
                            style: theme.textTheme.labelMedium!.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          GroupTotal(group, showDays: false),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (!collapsed)
            for (final child in group.children)
              if (group.nestedIds.contains(child.id))
                Stack(
                  children: [
                    PositionedDirectional(
                      start: 22,
                      top: 16,
                      child: Icon(
                        Icons.subdirectory_arrow_right_rounded,
                        color: theme.colorScheme.outline,
                        size: 22,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 33),
                      child: tile(child),
                    ),
                  ],
                )
              else
                _reference(
                  context,
                  child,
                  '${child.displayName(context)} · ${DateFormat.MMMd().format(child.date)}',
                ),
        ],
      ],
    );
  }
}
