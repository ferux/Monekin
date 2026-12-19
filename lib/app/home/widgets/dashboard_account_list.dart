import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/account_form.dart';
import 'package:monekin/app/accounts/details/account_details.dart';
import 'package:monekin/app/accounts/widgets/account_group.dart';
import 'package:monekin/app/accounts/widgets/account_name_style.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/date-utils/date_period_state.dart';
import 'package:monekin/core/presentation/widgets/card_with_header.dart';
import 'package:monekin/core/presentation/widgets/no_results.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/widgets/trending_value.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// A vertical list of the user's active accounts, where the accounts sharing a
/// group are collapsed into an expandable row.
class DashboardAccountList extends StatefulWidget {
  const DashboardAccountList({
    super.key,
    required this.dateRangeService,
    this.maxRowsToShow = 3,
  });

  final DatePeriodState dateRangeService;
  final int maxRowsToShow;

  @override
  State<DashboardAccountList> createState() => _DashboardAccountListState();
}

class _DashboardAccountListState extends State<DashboardAccountList>
    with SingleTickerProviderStateMixin {
  final _accounts = AccountService.instance.getAccounts(
    predicate: (acc, curr) => acc.closingDate.isNull(),
  );
  late final AnimationController _extraRowsController;
  late final Animation<double> _extraRowsSize;
  late final Animation<double> _chevronTurns;
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    _extraRowsController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 240),
          reverseDuration: const Duration(milliseconds: 200),
        )..addStatusListener((status) {
          // Keep the extra rows mounted until they finish collapsing.
          if (status == AnimationStatus.dismissed) setState(() {});
        });
    _extraRowsSize = _extraRowsController.drive(
      CurveTween(curve: Curves.fastOutSlowIn),
    );
    _chevronTurns = _extraRowsSize.drive(Tween<double>(begin: 0, end: 0.5));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        _extraRowsController.isAnimating) {
      _extraRowsController.value = _showAll ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _extraRowsController.dispose();
    super.dispose();
  }

  void _toggleExtraRows() {
    setState(() => _showAll = !_showAll);

    if (MediaQuery.disableAnimationsOf(context)) {
      _extraRowsController.value = _showAll ? 1 : 0;
    } else if (_showAll) {
      _extraRowsController.forward();
    } else {
      _extraRowsController.reverse();
    }
  }

  void _openCreateAccountForm() {
    RouteUtils.showResponsiveForm(const AccountFormPage());
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);

    return StreamBuilder(
      stream: _accounts,
      builder: (context, snapshot) {
        final accounts = snapshot.data;
        final rows = accounts == null ? null : groupAccounts(accounts);
        final isEmpty = rows != null && rows.isEmpty;
        final canExpand = (rows?.length ?? 0) > widget.maxRowsToShow;

        return CardWithHeader(
          title: t.home.my_accounts,
          bodyPadding: isEmpty
              ? EdgeInsets.zero
              : const EdgeInsets.only(top: 4, bottom: 8),
          headerAction: CardHeaderAction(
            icon: const Icon(Icons.add_rounded),
            text: t.account.form.create,
            onTap: _openCreateAccountForm,
          ),
          footer: canExpand
              ? CardFooterWithSingleButton(
                  text: _showAll
                      ? t.ui_actions.show_less
                      : t.ui_actions.see_all_count(n: accounts!.length),
                  icon: RotationTransition(
                    turns: _chevronTurns,
                    child: const Icon(Icons.expand_more),
                  ),
                  onButtonClick: _toggleExtraRows,
                )
              : null,
          body: _buildBody(context, rows),
        );
      },
    );
  }

  Widget _buildBody(BuildContext context, List<AccountRowData>? rows) {
    final t = Translations.of(context);

    if (rows == null) {
      return Column(
        children: [
          for (var i = 0; i < widget.maxRowsToShow; i++)
            const _AccountRowSkeleton(),
        ],
      );
    }

    if (rows.isEmpty) {
      return NoResults(
        showIllustration: false,
        icon: Icons.account_balance_wallet_outlined,
        title: t.home.no_accounts,
        description: t.home.no_accounts_descr,
        bottom: TextButton.icon(
          onPressed: _openCreateAccountForm,
          icon: const Icon(Icons.add_rounded),
          label: Text(t.account.form.create),
        ),
      );
    }

    final visibleRows = rows.take(widget.maxRowsToShow);
    final showExtraRows =
        rows.length > widget.maxRowsToShow &&
        (_showAll || !_extraRowsController.isDismissed);

    return Column(
      children: [
        ...visibleRows.map(_buildRow),
        if (showExtraRows)
          SizeTransition(
            alignment: Alignment.topCenter,
            sizeFactor: _extraRowsSize,
            child: Column(
              children: rows.skip(widget.maxRowsToShow).map(_buildRow).toList(),
            ),
          ),
      ],
    );
  }

  Widget _buildRow(AccountRowData row) {
    if (row.groupName == null || row.accounts.length == 1) {
      return _AccountRow(
        account: row.accounts.first,
        dateRangeService: widget.dateRangeService,
      );
    }

    return _AccountGroupRow(
      key: ValueKey(row.groupName),
      groupName: row.groupName!,
      accounts: row.accounts,
      dateRangeService: widget.dateRangeService,
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.account,
    required this.dateRangeService,
    this.showGroup = true,
  });

  final Account account;
  final DatePeriodState dateRangeService;
  final bool showGroup;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Hero(
        tag: 'dashboard-page__account-icon-${account.id}',
        child: account.displayIcon(context, size: 26),
      ),
      title: Text(
        account.label(showGroup: showGroup),
        style: accountNameStyle(context, account),
      ),
      subtitle: Text(account.formType.title(context)),
      onTap: () => RouteUtils.pushRoute(
        AccountDetailsPage(
          account: account,
          accountIconHeroTag: 'dashboard-page__account-icon-${account.id}',
          dateRangeService: dateRangeService,
        ),
      ),
      trailing: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          StreamBuilder(
            stream: AccountService.instance.getAccountMoney(account: account),
            builder: (context, snapshot) {
              final amount = snapshot.data;
              if (amount == null) return const SizedBox.shrink();

              return CurrencyDisplayer(
                amountToConvert: amount,
                currency: account.currency,
                compactView: amount >= 10000000,
                integerStyle: Theme.of(
                  context,
                ).textTheme.titleSmall!.copyWith(fontWeight: FontWeight.bold),
              );
            },
          ),
          StreamBuilder(
            stream: AccountService.instance.getAccountsBalanceRelativeChange(
              accounts: [account],
              startDate: dateRangeService.startDate,
              endDate: dateRangeService.endDate,
              convertToPreferredCurrency: false,
            ),
            builder: (context, snapshot) {
              final change = snapshot.data;
              if (change == null) return const SizedBox.shrink();

              return TrendingValue(
                percentage: change,
                decimalDigits: 0,
                fontSize: 12,
                padding: EdgeInsets.zero,
              );
            },
          ),
        ],
      ),
    );
  }
}

/// An expandable row that aggregates all the accounts of a group.
class _AccountGroupRow extends StatefulWidget {
  const _AccountGroupRow({
    super.key,
    required this.groupName,
    required this.accounts,
    required this.dateRangeService,
  });

  final String groupName;
  final List<Account> accounts;
  final DatePeriodState dateRangeService;

  @override
  State<_AccountGroupRow> createState() => _AccountGroupRowState();
}

class _AccountGroupRowState extends State<_AccountGroupRow> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    // Only a group whose accounts all share one currency can be summed as it
    // is; anything else has to go through the user preferred currency.
    final currencies = widget.accounts.map((a) => a.currency.code).toSet();
    final sharedCurrency = currencies.length == 1
        ? widget.accounts.first.currency
        : null;

    return ExpansionTile(
      // Changing the duration alone does not stop a running tile animation.
      key: ValueKey(disableAnimations),
      initiallyExpanded: _isExpanded,
      expansionAnimationStyle: disableAnimations
          ? AnimationStyle.noAnimation
          : null,
      shape: const Border(),
      collapsedShape: const Border(),
      childrenPadding: const EdgeInsets.only(left: 16),
      onExpansionChanged: (value) => setState(() => _isExpanded = value),
      leading: accountGroupIcon(context, widget.accounts, size: 26),
      // The expand affordance lives next to the name so the balance stays the
      // rightmost element, aligned with the standalone account rows.
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              widget.groupName,
              softWrap: false,
              overflow: TextOverflow.fade,
            ),
          ),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: _isExpanded ? 0.5 : 0,
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 200),
            child: Icon(
              Icons.expand_more,
              size: 20,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      subtitle: Text(t.account.group.accounts_count(n: widget.accounts.length)),
      trailing: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          StreamBuilder(
            stream: AccountService.instance.getAccountsMoney(
              accountIds: widget.accounts.map((a) => a.id),
              convertToPreferredCurrency: sharedCurrency == null,
            ),
            builder: (context, snapshot) {
              final amount = snapshot.data;
              if (amount == null) return const SizedBox.shrink();

              return CurrencyDisplayer(
                amountToConvert: amount,
                currency: sharedCurrency,
                compactView: amount >= 10000000,
                integerStyle: Theme.of(
                  context,
                ).textTheme.titleSmall!.copyWith(fontWeight: FontWeight.bold),
              );
            },
          ),
          StreamBuilder(
            stream: AccountService.instance.getAccountsBalanceRelativeChange(
              accounts: widget.accounts,
              startDate: widget.dateRangeService.startDate,
              endDate: widget.dateRangeService.endDate,
              convertToPreferredCurrency: sharedCurrency == null,
            ),
            builder: (context, snapshot) {
              final change = snapshot.data;
              if (change == null) return const SizedBox.shrink();

              return TrendingValue(
                percentage: change,
                decimalDigits: 0,
                fontSize: 12,
                padding: EdgeInsets.zero,
              );
            },
          ),
        ],
      ),
      children: [
        for (final account in widget.accounts)
          _AccountRow(
            account: account,
            dateRangeService: widget.dateRangeService,
            showGroup: false,
          ),
      ],
    );
  }
}

class _AccountRowSkeleton extends StatelessWidget {
  const _AccountRowSkeleton();

  @override
  Widget build(BuildContext context) {
    return Skeletonizer.zone(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            const Bone.circle(size: 40),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Bone.text(width: 120),
                  const SizedBox(height: 4),
                  Bone.text(width: 70),
                ],
              ),
            ),
            Bone.text(width: 60),
          ],
        ),
      ),
    );
  }
}
