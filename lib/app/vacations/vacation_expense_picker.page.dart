import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/core/database/services/vacation/vacation_report_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/transaction/transaction.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/number_ui_formatters/currency_displayer.dart';
import 'package:monekin/core/presentation/widgets/persistent_footer_button.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationExpensePickerPage extends StatefulWidget {
  const VacationExpensePickerPage({super.key, required this.trip});

  final Vacation trip;

  @override
  State<VacationExpensePickerPage> createState() =>
      _VacationExpensePickerPageState();
}

class _VacationExpensePickerPageState extends State<VacationExpensePickerPage> {
  static const _pageSize = 40;
  final Set<String> _selected = {};
  String _search = '';
  int _limit = _pageSize;
  bool _isSaving = false;
  late Stream<List<MoneyTransaction>> _expenses = _watchChoices();

  Stream<List<MoneyTransaction>> _watchChoices() {
    return VacationReportService.instance.watchUnlinkedExpenses(
      widget.trip.id,
      search: _search,
      limit: _limit,
    );
  }

  void _updateSearch(String value) {
    final search = value.trim();
    if (search == _search) return;

    setState(() {
      _search = search;
      _limit = _pageSize;
      _expenses = _watchChoices();
    });
  }

  void _loadMore() {
    setState(() {
      _limit += _pageSize;
      _expenses = _watchChoices();
    });
  }

  Future<void> _save() async {
    if (_isSaving || _selected.isEmpty) return;

    final labels = Translations.of(context).vacation;
    setState(() => _isSaving = true);
    try {
      await VacationService.instance.addExpenses(widget.trip.id, _selected);
      if (mounted) RouteUtils.popRoute();
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final labels = t.vacation;
    return PageFramework(
      title: labels.add_expenses,
      subtitle: Text(widget.trip.name),
      persistentFooterButtons: [
        PersistentFooterButton(
          child: FilledButton(
            onPressed: _selected.isEmpty || _isSaving ? null : _save,
            child: Text(
              _selected.isEmpty
                  ? t.ui_actions.add
                  : labels.add_selected(count: _selected.length),
            ),
          ),
        ),
      ],
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              onChanged: _updateSearch,
              decoration: InputDecoration(
                labelText: t.ui_actions.search,
                prefixIcon: const Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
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
                if (expenses.isEmpty) {
                  return Center(
                    child: Text(
                      _search.isEmpty
                          ? labels.no_available_expenses
                          : t.general.search_no_results,
                    ),
                  );
                }

                final showMore = expenses.length == _limit;
                return ListView.builder(
                  key: ValueKey(_search),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: expenses.length + (showMore ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == expenses.length) {
                      return TextButton(
                        onPressed: _loadMore,
                        child: Text(t.ui_actions.see_more),
                      );
                    }
                    return _expenseTile(context, expenses[index]);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _expenseTile(BuildContext context, MoneyTransaction expense) {
    final date = formatVacationDate(expense.date);
    return CheckboxListTile(
      value: _selected.contains(expense.id),
      title: Text(
        expense.displayName(context),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$date · ${expense.account.label()}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          CurrencyDisplayer(
            amountToConvert: expense.value,
            currency: expense.account.currency,
            integerStyle: Theme.of(context).textTheme.bodySmall!,
          ),
        ],
      ),
      onChanged: _isSaving
          ? null
          : (selected) {
              setState(() {
                if (selected == true) {
                  _selected.add(expense.id);
                } else {
                  _selected.remove(expense.id);
                }
              });
            },
    );
  }
}
