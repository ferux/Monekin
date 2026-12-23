import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/details/transaction_details.page.dart';
import 'package:monekin/app/transactions/form/transaction_form.page.dart';
import 'package:monekin/app/transactions/widgets/transaction_group.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/transaction/transaction_type.enum.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/styles/borders.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class LinkAction extends StatelessWidget {
  const LinkAction(this.transaction, {super.key});
  final MoneyTransaction transaction;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).ferux_links;
    return ActionChip(
      avatar: const Icon(Icons.link, size: 18),
      label: Text(t.link),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t.link_to(name: transaction.displayName(context)),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                _LinkActions(transaction, dismissSheet: true),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkActions extends StatelessWidget {
  const _LinkActions(this.transaction, {this.dismissSheet = false});
  final MoneyTransaction transaction;
  final bool dismissSheet;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).ferux_links;
    void open(Widget page) {
      if (dismissSheet) Navigator.of(context).pop();
      RouteUtils.showResponsiveForm(page);
    }

    return Center(
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: () => open(
              TransactionFormPage(
                mode: TransactionType.expense,
                fromAccount: transaction.account.isSaving
                    ? null
                    : transaction.account,
                parentTransaction: transaction,
              ),
            ),
            icon: const Icon(Icons.add),
            label: Text(t.create_new),
          ),
          TextButton.icon(
            onPressed: () => open(_LinkPicker(transaction)),
            icon: const Icon(Icons.link),
            label: Text(t.link_existing),
          ),
        ],
      ),
    );
  }
}

class LinkedTransactions extends StatefulWidget {
  const LinkedTransactions(this.row, {super.key});
  final TransactionRow row;

  @override
  State<LinkedTransactions> createState() => _LinkedTransactionsState();
}

class _LinkedTransactionsState extends State<LinkedTransactions> {
  bool expanded = true;

  Future<void> _unlink(MoneyTransaction parent) async {
    final t = Translations.of(context).ferux_links;
    try {
      await TransactionService.instance.unlinkTransaction(
        parent.id,
        widget.row.transaction.id,
      );
      if (mounted) MonekinSnackbar.success(SnackbarParams(t.unlinked));
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(t.save_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).ferux_links;
    final theme = Theme.of(context);
    final parent = widget.row.parent;
    final group = widget.row.group;

    return Container(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 16),
      decoration: cardSurfaceDecoration(context),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            if (parent != null) ...[
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        t.linked_to,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    TextButton(
                      onPressed: () => _unlink(parent),
                      child: Text(t.unlink),
                    ),
                  ],
                ),
              ),
              _MemberTile(parent),
            ],
            if (group != null) ...[
              Semantics(
                button: true,
                expanded: expanded,
                child: InkWell(
                  onTap: () => setState(() => expanded = !expanded),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                t.heading(count: group.children.length),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Icon(
                              expanded ? Icons.expand_less : Icons.expand_more,
                              color: theme.colorScheme.primary,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 24),
                          child: GroupTotal(group),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (expanded)
                for (final child in group.children) _MemberTile(child),
              const Divider(indent: 16, endIndent: 16),
              _LinkActions(widget.row.transaction),
            ],
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile(this.transaction, {this.selected, this.onSelect});
  final MoneyTransaction transaction;
  final bool? selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final tx = transaction;
    return ListTile(
      leading: tx.getDisplayIcon(context, size: 22, padding: 6),
      title: Text(
        tx.displayName(context),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${tx.account.label()} · ${DateFormat.MMMd().format(tx.date)}',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CurrencyDisplayer(
            amountToConvert: tx.value,
            currency: tx.account.currency,
            integerStyle: TextStyle(
              color: tx.type.color(context),
              fontWeight: FontWeight.bold,
            ),
          ),
          if (selected == null)
            const Icon(Icons.chevron_right, size: 20)
          else
            Checkbox(value: selected, onChanged: (_) => onSelect!()),
        ],
      ),
      onTap:
          onSelect ??
          () => RouteUtils.pushRoute(
            TransactionDetailsPage(transaction: tx, heroTag: null),
          ),
    );
  }
}

class _LinkPicker extends StatefulWidget {
  const _LinkPicker(this.parent);
  final MoneyTransaction parent;

  @override
  State<_LinkPicker> createState() => _LinkPickerState();
}

class _LinkPickerState extends State<_LinkPicker> {
  final selected = <String>{};
  String search = '';
  int limit = 50;
  bool saving = false;

  Future<void> _save() async {
    final t = Translations.of(context).ferux_links;
    setState(() => saving = true);
    try {
      await TransactionService.instance.linkTransactions(
        widget.parent.id,
        selected,
      );
      if (mounted) RouteUtils.popRoute();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        saving = false;
        selected.clear();
      });
      MonekinSnackbar.error(SnackbarParams(t.save_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          t.ferux_links.link_to(name: widget.parent.displayName(context)),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: t.ui_actions.search,
                ),
                onChanged: (value) => setState(() {
                  search = value.trim();
                  limit = 50;
                }),
              ),
            ),
            Expanded(
              child: StreamBuilder(
                stream: TransactionService.instance.linkCandidates(
                  widget.parent.id,
                  search,
                  limit + 1,
                ),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(child: Text(t.ferux_links.load_error));
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final candidates = snapshot.data!;
                  if (candidates.isEmpty) {
                    return Center(child: Text(t.general.search_no_results));
                  }

                  return ListView.builder(
                    itemCount: candidates.length,
                    itemBuilder: (context, index) {
                      if (index == limit) {
                        return TextButton(
                          onPressed: () => setState(() => limit += 50),
                          child: Text(t.ui_actions.see_more),
                        );
                      }
                      final tx = candidates[index];
                      return _MemberTile(
                        tx,
                        selected: selected.contains(tx.id),
                        onSelect: () {
                          if (saving) return;
                          setState(() {
                            if (!selected.remove(tx.id)) selected.add(tx.id);
                          });
                        },
                      );
                    },
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: selected.isEmpty || saving ? null : _save,
                child: Text(t.ferux_links.link_count(n: selected.length)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
