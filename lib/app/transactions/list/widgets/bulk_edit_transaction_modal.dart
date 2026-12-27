import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/categories/selectors/category_picker.dart';
import 'package:monekin/app/tags/tags_selector.modal.dart';
import 'package:monekin/app/transactions/form/dialogs/transaction_status_selector.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/category/category.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/modal_container.dart';
import 'package:monekin/core/presentation/widgets/outlined_button_stacked.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/core/utils/date_time_picker.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class BulkEditTransactionModal extends StatelessWidget {
  const BulkEditTransactionModal({
    super.key,
    required this.transactionsToEdit,
    required this.onSuccess,
  });

  final List<MoneyTransaction> transactionsToEdit;
  final void Function() onSuccess;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);

    return ModalContainer(
      title: t.transaction.edit_multiple,
      subtitle: t.transaction.list.selected_long(n: transactionsToEdit.length),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            _buildSelectOption(
              text: t.transaction.list.bulk_edit.dates,
              iconData: Icons.calendar_month,
              onTap: () =>
                  openDateTimePicker(
                    context,
                    showTimePickerAfterDate: true,
                  ).then((date) {
                    if (date == null) return;
                    performUpdates(
                      TransactionService.instance.updateTransactions(
                        transactionsToEdit.map((e) => e.copyWith(date: date)),
                      ),
                    );
                  }),
            ),
            const SizedBox(height: 8),
            _buildSelectOption(
              text: t.transaction.list.bulk_edit.categories,
              iconData: Icons.category_rounded,
              onTap: () {
                showCategoryPickerModal(
                  context,
                  modal: CategoryPicker(
                    selectedCategory: null,
                    categoryType: CategoryType.values,
                  ),
                ).then((modalRes) {
                  if (modalRes == null) return;
                  performUpdates(
                    TransactionService.instance.updateTransactions(
                      transactionsToEdit.map(
                        (e) => e.copyWith(categoryID: Value(modalRes.id)),
                      ),
                    ),
                  );
                });
              },
            ),
            const SizedBox(height: 8),
            _buildSelectOption(
              text: t.transaction.list.bulk_edit.status,
              iconData: Icons.fullscreen_rounded,
              onTap: () {
                showTransactionStatusModal(context, initialStatus: null).then((
                  modalRes,
                ) {
                  if (modalRes == null) return;
                  performUpdates(
                    TransactionService.instance.updateTransactions(
                      transactionsToEdit.map(
                        (e) => e.copyWith(status: Value(modalRes.result)),
                      ),
                    ),
                  );
                });
              },
            ),
            const SizedBox(height: 8),
            _buildSelectOption(
              text: t.transaction.list.bulk_edit.tags,
              iconData: Icons.label_rounded,
              onTap: () {
                final allTagSets = transactionsToEdit
                    .map((e) => e.tags)
                    .toList();

                final selectedTags = allTagSets
                    .reduce(
                      (a, b) => a
                          .where((tag) => b.any((t) => t.id == tag.id))
                          .toList(),
                    )
                    .cast<Tag?>();

                final indeterminateTags = allTagSets
                    .expand((tags) => tags)
                    .toSet()
                    .where((tag) => !selectedTags.any((s) => s?.id == tag.id))
                    .cast<Tag?>()
                    .toList();

                showTagListModal(
                  context,
                  modal: TagSelector(
                    allowEmptySubmit: true,
                    includeNullTag: false,
                    selectedTags: selectedTags,
                    indeterminateTags: indeterminateTags,
                  ),
                ).then((modalRes) {
                  if (modalRes == null) return;

                  final tagsToAdd = modalRes.selectedTags
                      .whereType<Tag>()
                      .toList();

                  final tagsToRemove = [
                    ...selectedTags.whereType<Tag>().where(
                      (t) => !modalRes.selectedTags.any((s) => s?.id == t.id),
                    ),
                    ...modalRes.explicitlyRemovedTags.whereType<Tag>(),
                  ];

                  final removedIds = tagsToRemove.map((tag) => tag.id).toSet();
                  final updatedTags = {
                    for (final row in transactionsToEdit)
                      row.id: {
                        ...row.tags.map((tag) => tag.id),
                        ...tagsToAdd.map((tag) => tag.id),
                      }.difference(removedIds).toList(),
                  };

                  performUpdates(
                    TagService.instance.replaceTransactionTags(updatedTags),
                  );
                });
              },
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  OutlinedButtonStacked _buildSelectOption({
    required void Function()? onTap,
    required String text,
    required IconData iconData,
  }) {
    return OutlinedButtonStacked(
      text: text,
      onTap: onTap,
      alignLeft: true,
      alignBeside: true,
      fontSize: 18,
      padding: const EdgeInsets.all(16),
      iconData: iconData,
    );
  }

  void performUpdates(Future<void> update) {
    RouteUtils.popRoute();

    update
        .then((_) {
          MonekinSnackbar.success(
            transactionsToEdit.length <= 1
                ? SnackbarParams(t.transaction.edit_success)
                : SnackbarParams(
                    t.transaction.edit_multiple_success(
                      x: transactionsToEdit.length,
                    ),
                  ),
          );
          onSuccess();
        })
        .catchError((err) {
          MonekinSnackbar.error(switch (err) {
            SavingsAccountException() => SnackbarParams(
              t.ferux_links.savings_transfer_only,
            ),
            MissingTransactionException() => SnackbarParams(
              t.transaction.list.transaction_missing,
            ),
            LinkedRecurrenceException() => SnackbarParams(
              t.ferux_links.unlink_before_repeat,
            ),
            _ => SnackbarParams.fromError(err),
          });
        });
  }
}
