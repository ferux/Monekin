import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/presentation/widgets/persistent_footer_button.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/core/utils/constants.dart';
import 'package:monekin/core/utils/date_time_picker.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationFormPage extends StatefulWidget {
  const VacationFormPage({super.key, this.trip});

  final Vacation? trip;

  @override
  State<VacationFormPage> createState() => _VacationFormPageState();
}

class _VacationFormPageState extends State<VacationFormPage> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.trip?.name);
  late DateTime _start =
      widget.trip?.startDate ?? DateUtils.dateOnly(DateTime.now());
  late DateTime _end = widget.trip?.endDate ?? _start;
  bool _isSaving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickDate({required bool start}) async {
    final chosen = await openDateTimePicker(
      context,
      showTimePickerAfterDate: false,
      initialDate: start ? _start : _end,
    );
    if (chosen == null || !mounted) return;

    setState(() {
      if (start) {
        _start = chosen;
        if (_end.isBefore(_start)) _end = _start;
      } else {
        _end = chosen;
      }
    });
  }

  Future<void> _save() async {
    if (_isSaving || !_form.currentState!.validate()) return;

    final labels = Translations.of(context).vacation;
    if (_end.isBefore(_start)) {
      MonekinSnackbar.warning(SnackbarParams(labels.reversed_dates));
      return;
    }

    final service = VacationService.instance;
    final trip = widget.trip;
    final name = _name.text.trim();
    setState(() => _isSaving = true);
    try {
      if (trip == null) {
        await service.createVacation(
          name: name,
          startDate: _start,
          endDate: _end,
        );
      } else {
        await service.updateVacation(
          trip.id,
          name: name,
          startDate: _start,
          endDate: _end,
        );
      }
      if (mounted) RouteUtils.popRoute();
    } on VacationValidationException catch (error) {
      if (!mounted) return;
      final message = switch (error.issue) {
        VacationValidationIssue.emptyName => labels.name_required,
        VacationValidationIssue.reversedDates => labels.reversed_dates,
        VacationValidationIssue.duplicateName => labels.duplicate_name,
        VacationValidationIssue.overlappingDates => labels.overlapping_dates,
        VacationValidationIssue.forbiddenCharacter => Translations.of(
          context,
        ).tags.form.forbidden_char_error,
      };
      MonekinSnackbar.warning(SnackbarParams(message));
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
      title: widget.trip == null ? labels.add_trip : labels.edit_trip,
      persistentFooterButtons: [
        PersistentFooterButton(
          child: FilledButton(
            onPressed: _isSaving ? null : _save,
            child: Text(t.ui_actions.save),
          ),
        ),
      ],
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _name,
              enabled: !_isSaving,
              maxLength: maxLabelLenghtForDisplayNames,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: labels.trip_name),
              validator: (value) => value == null || value.trim().isEmpty
                  ? labels.name_required
                  : null,
            ),
            const SizedBox(height: 16),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: Text(labels.starts),
                    subtitle: Text(formatVacationDate(_start)),
                    onTap: _isSaving ? null : () => _pickDate(start: true),
                  ),
                  const Divider(height: 0),
                  ListTile(
                    leading: const Icon(Icons.event_available_outlined),
                    title: Text(labels.ends),
                    subtitle: Text(formatVacationDate(_end)),
                    onTap: _isSaving ? null : () => _pickDate(start: false),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                labels.date_description,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
