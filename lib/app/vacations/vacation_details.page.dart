import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/transactions/list/widgets/transaction_list_tile.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/app/vacations/vacation_expense_picker.page.dart';
import 'package:monekin/app/vacations/vacation_form.page.dart';
import 'package:monekin/core/database/services/vacation/vacation_report_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/confirm_dialog.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationDetailsPage extends StatefulWidget {
  const VacationDetailsPage({super.key, required this.trip});

  final Vacation trip;

  @override
  State<VacationDetailsPage> createState() => _VacationDetailsPageState();
}

class _VacationDetailsPageState extends State<VacationDetailsPage> {
  late final _trip = VacationService.instance.watchVacations().map(
    (trips) => trips.where((trip) => trip.id == widget.trip.id).firstOrNull,
  );
  late final _expenses = VacationReportService.instance.watchTripExpenses(
    widget.trip.id,
  );

  Future<void> _removeTrip() async {
    final t = Translations.of(context);
    final confirmed = await confirmDialog(
      context,
      icon: Icons.delete_outline,
      dialogTitle: t.vacation.remove_trip,
      contentParagraphs: [Text(t.vacation.remove_trip_confirmation)],
      confirmationText: t.ui_actions.delete,
    );
    if (confirmed != true || !mounted) return;

    try {
      await VacationService.instance.removeVacation(widget.trip.id);
      if (mounted) RouteUtils.popRoute();
    } catch (_) {
      if (mounted) {
        MonekinSnackbar.error(SnackbarParams(t.vacation.update_error));
      }
    }
  }

  Future<void> _removeExpense(MoneyTransaction expense) async {
    final labels = Translations.of(context).vacation;
    try {
      await VacationService.instance.removeExpense(widget.trip.id, expense.id);
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    return StreamBuilder<Vacation?>(
      stream: _trip,
      initialData: widget.trip,
      builder: (context, snapshot) {
        final trip = snapshot.data;
        return PageFramework(
          title: trip?.name ?? labels.trips_title,
          subtitle: trip == null
              ? null
              : Text(formatVacationDates(context, trip)),
          appBarActions: [
            if (trip != null) ...[
              IconButton(
                tooltip: labels.edit_trip,
                icon: const Icon(Icons.edit_outlined),
                onPressed: () =>
                    RouteUtils.showResponsiveForm(VacationFormPage(trip: trip)),
              ),
              IconButton(
                tooltip: labels.remove_trip,
                icon: const Icon(Icons.delete_outline),
                onPressed: _removeTrip,
              ),
            ],
          ],
          body: trip == null || snapshot.hasError
              ? Center(child: Text(labels.trip_unavailable))
              : _buildReport(context),
        );
      },
    );
  }

  Widget _buildReport(BuildContext context) {
    final labels = Translations.of(context).vacation;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: StreamBuilder<List<MoneyTransaction>>(
          stream: _expenses,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text(labels.read_error));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            final expenses = snapshot.data!;
            return ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: expenses.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) return _summary(context, expenses);

                final expense = expenses[index - 1];
                return Row(
                  children: [
                    Expanded(
                      child: TransactionListTile(
                        transaction: expense,
                        heroTag: null,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.link_off),
                      tooltip: labels.remove_expense,
                      onPressed: () => _removeExpense(expense),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _summary(BuildContext context, List<MoneyTransaction> expenses) {
    final labels = Translations.of(context).vacation;
    final theme = Theme.of(context);
    final accountCurrencies = expenses
        .map((expense) => expense.account.currencyId)
        .toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  labels.trip_spend,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 4),
                StreamBuilder<List<String>>(
                  stream: VacationReportService.instance.watchMissingRateCodes(
                    accountCurrencies,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.hasError) return Text(labels.read_error);
                    if (snapshot.connectionState == ConnectionState.waiting ||
                        !snapshot.hasData) {
                      return const LinearProgressIndicator();
                    }

                    final missing = snapshot.data!;
                    if (missing.isNotEmpty) {
                      return Text(
                        labels.rates_missing(currencies: missing.join(', ')),
                      );
                    }

                    return CurrencyDisplayer(
                      amountToConvert: VacationReportService.totalSpend(
                        expenses,
                      ),
                      integerStyle: theme.textTheme.headlineMedium!.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.bold,
                      ),
                    );
                  },
                ),
                if (accountCurrencies.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      labels.rate_description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(labels.linked_expenses, style: theme.textTheme.titleMedium),
              Text(labels.link_description),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.add_link),
                label: Text(labels.add_expenses),
                onPressed: () => RouteUtils.showResponsiveForm(
                  VacationExpensePickerPage(trip: widget.trip),
                ),
              ),
              if (expenses.isEmpty) Text(labels.no_expenses),
            ],
          ),
        ),
      ],
    );
  }
}
