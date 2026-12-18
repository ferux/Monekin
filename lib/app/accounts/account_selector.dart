import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/accounts/widgets/account_tile_style.dart';
import 'package:monekin/app/categories/selectors/draggableScrollableKeyboardAware.mixin.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/utils/drift_utils.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/presentation/app_colors.dart';
import 'package:monekin/core/presentation/widgets/bottomSheetFooter.dart';
import 'package:monekin/core/presentation/widgets/count_indicator.dart';
import 'package:monekin/core/presentation/widgets/modal_container.dart';
import 'package:monekin/core/presentation/widgets/scrollable_with_bottom_gradient.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

Future<List<Account>?> showAccountSelectorBottomSheet(
  BuildContext context,
  AccountSelectorModal accountSelector,
) {
  return RouteUtils.showResponsiveModal<List<Account>>(
    context,
    builder: (context) {
      return accountSelector;
    },
  );
}

class AccountSelectorModal extends StatefulWidget {
  const AccountSelectorModal({
    super.key,
    required this.allowMultiSelection,
    required this.filterSavingAccounts,
    this.includeArchivedAccounts = true,
    this.trackingMode,
    this.selectedAccounts = const [],
  });

  final bool allowMultiSelection;
  final bool filterSavingAccounts;
  final bool includeArchivedAccounts;
  final AccountTrackingMode? trackingMode;

  final List<Account> selectedAccounts;

  @override
  State<AccountSelectorModal> createState() => _AccountSelectorModalState();
}

class _AccountSelectorModalState extends State<AccountSelectorModal>
    with DraggableScrollableKeyboardAware {
  late List<Account> selectedAccounts;
  late final _accounts = AccountService.instance.getAccounts(
    predicate: (acc, curr) => buildDriftExpr([
      if (widget.filterSavingAccounts) acc.isSaving.equals(false),
      if (!widget.includeArchivedAccounts) acc.closingDate.isNull(),
      if (widget.trackingMode != null)
        acc.trackingMode.equalsValue(widget.trackingMode!),
    ]),
  );

  String searchValue = '';

  @override
  void initState() {
    super.initState();

    selectedAccounts = [...widget.selectedAccounts];
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);

    final sheet = buildDraggableSheet(
      minChildSize: 0.64,
      defaultSize: 0.65,
      builder: (context, scrollController) {
        return ModalContainer(
          title: widget.allowMultiSelection
              ? t.account.select.multiple
              : t.account.select.one,
          titleBuilder: !widget.allowMultiSelection || selectedAccounts.isEmpty
              ? null
              : (title) {
                  return Row(
                    children: [
                      Text(title),
                      const SizedBox(width: 12),
                      CountIndicator(selectedAccounts.length),
                    ],
                  );
                },
          body: StreamBuilder(
            stream: _accounts,
            builder: (context, snapshot) {
              final accounts = snapshot.data
                  ?.where((account) => account.matchesSearch(searchValue))
                  .toList();

              return Column(
                children: [
                  TextField(
                    focusNode: searchFocusNode,
                    autofocus: ModalPresentation.isPopover(context),
                    decoration: InputDecoration(
                      filled: false,
                      isDense: false,
                      hintText: t.currencies.search,
                      labelText: t.general.tap_to_search,
                      floatingLabelStyle: const TextStyle(height: -0.0005),
                      prefixIcon: const Icon(Icons.search),
                      border: const UnderlineInputBorder(),
                    ),
                    onChanged: (value) {
                      searchValue = value;
                      rebuild();
                    },
                  ),
                  if (widget.allowMultiSelection)
                    buildSelectAllButton(accounts ?? const []),
                  buildAccountList(accounts, scrollController),
                ],
              );
            },
          ),
          footer:
              !widget.allowMultiSelection ||
                  ModalPresentation.isPopover(context)
              ? null
              : BottomSheetFooter(
                  onSaved: selectedAccounts.isNotEmpty
                      ? () => RouteUtils.popRoute(selectedAccounts)
                      : null,
                ),
        );
      },
    );

    // Multi-select popovers have no save button: apply the current selection
    // when the popover is dismissed. Single-select already closes on tap.
    if (widget.allowMultiSelection) {
      return PopoverCommitOnDismiss(
        onCommit: () => RouteUtils.popRoute(selectedAccounts),
        child: sheet,
      );
    }

    return sheet;
  }

  Widget buildSelectAllButton(List<Account> accounts) {
    final visibleIds = accounts.map((account) => account.id).toSet();
    final selectedIds = selectedAccounts.map((account) => account.id).toSet();
    final selectedCount = visibleIds.intersection(selectedIds).length;

    return CheckboxListTile(
      value: selectedCount == 0
          ? false
          : selectedCount == accounts.length
          ? true
          : null,
      tristate: true,
      title: Text(
        t.ui_actions.select_all,
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      enabled: accounts.isNotEmpty,
      onChanged: (value) {
        if (value == true) {
          selectedAccounts.addAll(
            accounts.whereNot((account) => selectedIds.contains(account.id)),
          );
        } else {
          selectedAccounts.removeWhere(
            (account) => visibleIds.contains(account.id),
          );
        }

        rebuild();
      },
    );
  }

  Widget buildAccountList(
    List<Account>? allAccounts,
    ScrollController scrollController,
  ) {
    if (allAccounts == null) {
      return const LinearProgressIndicator();
    }

    if (allAccounts.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(t.account.no_accounts, textAlign: TextAlign.center),
      );
    }

    return Expanded(
      child: Stack(
        children: [
          ListView.separated(
            controller: scrollController,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: allAccounts.length,
            padding: const EdgeInsets.only(bottom: 16, top: 4),
            separatorBuilder: (context, i) {
              return const Divider(height: 0);
            },
            itemBuilder: (context, index) {
              final account = allAccounts[index];
              final tileColor = excludedAccountsTileColor(context, [account]);

              if (!widget.allowMultiSelection) {
                return RadioListTile(
                  value: account.id,
                  tileColor: tileColor,
                  title: Text(account.label()),
                  secondary: account.displayIcon(context),
                  groupValue: selectedAccounts.firstOrNull?.id,
                  onChanged: (value) {
                    setState(() {
                      selectedAccounts = [account];

                      RouteUtils.popRoute(selectedAccounts);
                    });
                  },
                );
              } else {
                return CheckboxListTile(
                  value: selectedAccounts.map((e) => e.id).contains(account.id),
                  tileColor: tileColor,
                  title: Text(account.label()),
                  secondary: account.displayIcon(context),
                  onChanged: (value) {
                    if (value == true) {
                      selectedAccounts.add(account);
                    } else {
                      selectedAccounts.removeWhere(
                        (element) => element.id == account.id,
                      );
                    }

                    rebuild();
                  },
                );
              }
            },
          ),
          if (widget.allowMultiSelection)
            ScrollableWithBottomGradient.buildPositionedGradient(
              AppColors.of(context).modalBackground,
            ),
        ],
      ),
    );
  }
}
