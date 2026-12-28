import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_date_separator.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_tile.dart';
import 'package:monekin/app/transactions/widgets/transaction_group.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/presentation/widgets/transaction_filter/transaction_filter_set.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:rxdart/rxdart.dart';

class TransactionListComponent extends StatefulWidget {
  const TransactionListComponent({
    super.key,
    required this.filters,
    this.showGroupDivider = true,
    this.orderBy,
    this.limit = 40,
    this.onLoading = const Column(children: [LinearProgressIndicator()]),
    required this.onEmptyList,
    this.isScrollable = false,
    this.separateUpcoming = true,
    this.scrollController,
    this.tileBuilder,
    this.listPadding = const EdgeInsets.all(0),
  });

  final TransactionFilterSet filters;

  final TransactionQueryOrderBy? orderBy;
  final int limit;

  /// Widget to display while the transactions are loading
  final Widget onLoading;

  /// Widget to display if there are no transactions to display based on the passed params
  final Widget onEmptyList;

  final bool showGroupDivider;

  final ScrollController? scrollController;

  final bool isScrollable;

  /// Whether to pull the transactions that are not settled yet (future ones,
  /// recurrency rules and the pending ones) into their own section above the
  /// list. Only takes effect when [isScrollable] is `true`. Defaults to `true`
  final bool separateUpcoming;

  final TransactionListTile Function(MoneyTransaction transaction)? tileBuilder;

  final EdgeInsets? listPadding;

  @override
  State<TransactionListComponent> createState() =>
      TransactionListComponentState();
}

class TransactionListComponentState extends State<TransactionListComponent> {
  late ScrollController listScrollController;
  int currentPage = 1;
  final _collapsed = <String>{};
  bool _returningFromHistory = false;

  Widget _buildRow(TransactionRow row) {
    final id = row.transaction.id;
    return StatefulBuilder(
      key: ValueKey(id),
      builder: (context, update) => LinkedLedgerRow(
        row: row,
        tile: buildTile,
        filtered: widget.filters.hasFilter,
        collapsed: _collapsed.contains(id),
        toggle: () {
          update(() {
            if (!_collapsed.remove(id)) _collapsed.add(id);
          });
          if (_collapsed.contains(id)) _fillViewport();
        },
      ),
    );
  }

  int _loadedCount = 0;
  bool _checkingViewport = false;
  bool get _hasFullPage =>
      widget.limit > 0 && _loadedCount >= widget.limit * currentPage;

  // A collapsed group can consume several full pages of transactions.
  void _pageLoaded(int paymentCount) {
    _loadedCount = paymentCount;
    if (_collapsed.isNotEmpty) _fillViewport();
  }

  void _fillViewport() {
    if (!widget.isScrollable || _checkingViewport || !_hasFullPage) return;
    _checkingViewport = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkingViewport = false;
      if (!mounted || !listScrollController.hasClients) return;
      if (_hasFullPage && listScrollController.position.maxScrollExtent == 0) {
        setState(() => currentPage++);
      }
    });
  }

  @override
  void initState() {
    super.initState();

    listScrollController = widget.scrollController ?? ScrollController();

    listScrollController.addListener(_loadMore);
  }

  void _loadMore() {
    final position = listScrollController.position;
    if (_hasFullPage &&
        position.pixels >= position.maxScrollExtent &&
        !position.outOfRange) {
      setState(() => currentPage++);
    }
  }

  @override
  void dispose() {
    listScrollController.removeListener(_loadMore);
    if (widget.scrollController == null) {
      listScrollController.dispose();
    }

    super.dispose();
  }

  TransactionListTile buildTile(MoneyTransaction transaction) {
    if (widget.tileBuilder != null) {
      return widget.tileBuilder!(transaction);
    }

    return TransactionListTile(
      transaction: transaction,
      showDateTime: !widget.showGroupDivider,
      heroTag: null,
      applySwipeActions: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isScrollable || !widget.separateUpcoming) {
      return StreamBuilder(
        stream: TransactionService.instance
            .getTransactions(
              filters: widget.filters,
              limit: widget.limit * currentPage,
              orderBy: widget.orderBy,
            )
            .asyncMap(TransactionService.instance.readLedgerPage),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Text(Translations.of(context).ferux_links.load_error),
            );
          }
          if (!snapshot.hasData) {
            return widget.onLoading;
          }

          final page = snapshot.data!;
          if (page.rows.isEmpty) {
            return widget.onEmptyList;
          }

          return buildFlatList(page.rows, paymentCount: page.paymentCount);
        },
      );
    }

    return StreamBuilder(
      stream:
          Rx.combineLatest2(
            TransactionService.instance.getTransactionsBySettlement(
              settled: false,
              filters: widget.filters,
            ),
            TransactionService.instance.getTransactionsBySettlement(
              settled: true,
              filters: widget.filters,
              orderBy: widget.orderBy,
              limit: widget.limit * currentPage,
            ),
            (upcoming, settled) => (upcoming: upcoming, settled: settled),
          ).asyncMap(
            (page) async => (
              upcoming: await TransactionService.instance.readLedgerPage(
                page.upcoming,
              ),
              settled: await TransactionService.instance.readLedgerPage(
                page.settled,
              ),
            ),
          ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text(Translations.of(context).ferux_links.load_error),
          );
        }
        if (!snapshot.hasData) {
          return widget.onLoading;
        }

        final (:upcoming, :settled) = snapshot.data!;

        if (upcoming.rows.isEmpty && settled.rows.isEmpty) {
          return widget.onEmptyList;
        }

        return buildSplittedList(
          upcoming: upcoming.rows,
          settled: settled.rows,
          upcomingCount: upcoming.paymentCount,
          settledCount: settled.paymentCount,
        );
      },
    );
  }

  Widget buildFlatList(
    List<TransactionRow> transactions, {
    required int paymentCount,
  }) {
    _pageLoaded(paymentCount);
    return ListView.separated(
      physics: widget.isScrollable
          ? null
          : const NeverScrollableScrollPhysics(),
      itemCount: transactions.length + 1,
      controller: listScrollController,
      padding: widget.listPadding,
      shrinkWrap: !widget.isScrollable,
      itemBuilder: (context, index) {
        if (index == 0) {
          if (!widget.showGroupDivider) return Container();

          return TransactionListDateSeparator(
            filters: widget.filters,
            date: transactions[0].transaction.date,
          );
        }

        final transaction = transactions[index - 1];
        return _buildRow(transaction);
      },
      separatorBuilder: (context, index) {
        if (index == 0 || index >= transactions.length) {
          return const SizedBox.shrink();
        }

        if (!widget.showGroupDivider ||
            index >= 1 &&
                DateUtils.isSameDay(
                  transactions[index - 1].transaction.date,
                  transactions[index].transaction.date,
                )) {
          // Separator between transactions in the same group
          return const SizedBox.shrink();
        }

        return TransactionListDateSeparator(
          filters: widget.filters,
          date: transactions[index].transaction.date,
        );
      },
    );
  }

  /// Renders the [settled] transactions below the viewport anchor and the
  /// [upcoming] ones above it, so that the user can scroll up to reach the
  /// payments that are still to be made.
  ///
  /// [upcoming] must be sorted oldest-first: within a sliver placed before the
  /// anchor, the child at index 0 is the one laid out closest to it.
  Widget buildSplittedList({
    required List<TransactionRow> upcoming,
    required List<TransactionRow> settled,
    required int upcomingCount,
    required int settledCount,
  }) {
    const centerKey = ValueKey('center-list');
    _pageLoaded(settledCount);

    final list = CustomScrollView(
      controller: listScrollController,
      center: centerKey,
      physics: _UpcomingScrollPhysics(() => _returningFromHistory),
      slivers: [
        if (upcoming.isNotEmpty)
          SliverPadding(
            padding: widget.listPadding != null
                ? widget.listPadding!.copyWith(bottom: 8)
                : EdgeInsets.zero,
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final transaction = upcoming[index].transaction;

                bool showHeader = false;
                if (widget.showGroupDivider) {
                  if (index == upcoming.length - 1) {
                    showHeader = true;
                  } else {
                    final nextTransaction = upcoming[index + 1].transaction;
                    if (!DateUtils.isSameDay(
                      transaction.date,
                      nextTransaction.date,
                    )) {
                      showHeader = true;
                    }
                  }
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showHeader)
                      TransactionListDateSeparator(
                        filters: widget.filters,
                        date: transaction.date,
                      ),
                    Opacity(opacity: 0.5, child: _buildRow(upcoming[index])),
                  ],
                );
              }, childCount: upcoming.length),
            ),
          ),
        SliverPadding(
          padding: widget.listPadding != null
              ? widget.listPadding!.copyWith(top: 0)
              : EdgeInsets.zero,
          key: centerKey,
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              if (upcoming.isNotEmpty) {
                if (index == 0) {
                  return _UpcomingTransactionsBanner(
                    count: upcomingCount,
                    bottomPadding: widget.listPadding?.bottom ?? 0,
                  );
                }
                index = index - 1;
              }

              if (index >= settled.length) return null;

              final transaction = settled[index].transaction;

              bool showHeader = false;
              if (widget.showGroupDivider) {
                if (index == 0) {
                  showHeader = true;
                } else {
                  final prevTransaction = settled[index - 1].transaction;
                  if (!DateUtils.isSameDay(
                    transaction.date,
                    prevTransaction.date,
                  )) {
                    showHeader = true;
                  }
                }
              }

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showHeader)
                    TransactionListDateSeparator(
                      filters: widget.filters,
                      date: transaction.date,
                    ),
                  _buildRow(settled[index]),
                ],
              );
            }, childCount: settled.length + (upcoming.isNotEmpty ? 1 : 0)),
          ),
        ),
      ],
    );

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;

        // A drag and its fling share one scroll start. Only the next gesture
        // at the anchor can reveal the sliver above it.
        if (notification is ScrollStartNotification) {
          _returningFromHistory =
              notification.dragDetails != null &&
              notification.metrics.pixels > 0;
        } else if (notification is ScrollUpdateNotification &&
            notification.dragDetails != null &&
            notification.metrics.pixels > 0) {
          _returningFromHistory = true;
        }
        return false;
      },
      child: list,
    );
  }
}

class _UpcomingScrollPhysics extends BouncingScrollPhysics {
  const _UpcomingScrollPhysics(this.returningFromHistory, {super.parent});

  final bool Function() returningFromHistory;

  @override
  _UpcomingScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _UpcomingScrollPhysics(
        returningFromHistory,
        parent: buildParent(ancestor),
      );

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (position.minScrollExtent < 0 &&
        position.pixels >= 0 &&
        value < 0 &&
        returningFromHistory()) {
      return value;
    }

    return super.applyBoundaryConditions(position, value);
  }
}

class _UpcomingTransactionsBanner extends StatelessWidget {
  const _UpcomingTransactionsBanner({
    required this.count,
    required this.bottomPadding,
  });

  final int count;
  final double bottomPadding;

  Future<void> _toggleUpcoming(
    BuildContext context,
    ScrollPosition position,
  ) async {
    // Keep the entire tap target above the floating action button, even
    // when the upcoming section is taller than the viewport.
    final available = math.max(
      0.0,
      position.viewportDimension - context.size!.height - bottomPadding,
    );
    final target = position.pixels < 0
        ? 0.0
        : math.max(position.minScrollExtent, -available);

    if (MediaQuery.disableAnimationsOf(context)) {
      position.jumpTo(target);
      return;
    }

    await position.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final position = Scrollable.of(context).position;
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return ListenableBuilder(
      listenable: position,
      child: Text(
        t.transaction.list.upcoming(n: count),
        textAlign: TextAlign.center,
        style: theme.textTheme.labelLarge?.copyWith(color: primary),
      ),
      builder: (_, label) {
        final expanded = position.pixels < 0;
        final arrow = Icon(
          expanded
              ? Icons.keyboard_arrow_down_rounded
              : Icons.keyboard_arrow_up_rounded,
          size: 16,
          color: primary,
        );

        return Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Semantics(
            button: true,
            expanded: expanded,
            child: Material(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
              child: InkWell(
                onTap: () => _toggleUpcoming(context, position),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      arrow,
                      Expanded(child: label!),
                      arrow,
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
