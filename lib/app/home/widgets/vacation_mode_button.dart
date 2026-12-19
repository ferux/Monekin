import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/app/vacations/vacations.page.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/tags/tag.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:rxdart/rxdart.dart';

class VacationModeButton extends StatefulWidget {
  const VacationModeButton({super.key});

  @override
  State<VacationModeButton> createState() => _VacationModeButtonState();
}

class _VacationModeButtonState extends State<VacationModeButton> {
  final _today = VacationDay();
  final _vacationModes = Rx.combineLatest2(
    VacationService.instance.watchVacations(),
    TagService.instance.watchVacationMode(),
    (vacations, mode) => (
      vacations: vacations,
      rememberedTag: mode.tag,
      isIndefiniteEnabled: mode.isEnabled,
    ),
  );

  @override
  void dispose() {
    _today.dispose();
    super.dispose();
  }

  Future<void> _setIndefiniteEnabled(bool enabled) async {
    final labels = Translations.of(context).vacation;
    try {
      if (enabled) {
        await TagService.instance.enableRememberedVacationTag();
      } else {
        await TagService.instance.setVacationTag(null);
      }
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    }
  }

  Widget _tagLabel(String name) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.22,
      ),
      child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    void openVacations() => RouteUtils.pushRoute(const VacationsPage());

    return StreamBuilder<
      ({List<Vacation> vacations, Tag? rememberedTag, bool isIndefiniteEnabled})
    >(
      stream: _vacationModes,
      builder: (context, snapshot) {
        final modes = snapshot.data;
        return ValueListenableBuilder<DateTime>(
          valueListenable: _today,
          builder: (context, today, _) {
            final currentTrip = modes?.vacations
                .where((trip) => trip.includesDate(today))
                .firstOrNull;
            final rememberedTag = modes?.rememberedTag;
            final isIndefiniteEnabled = modes?.isIndefiniteEnabled ?? false;
            final label =
                currentTrip?.name ??
                (isIndefiniteEnabled ? rememberedTag?.name : null);
            if (label == null) {
              final vacationsButton = IconButton.filledTonal(
                tooltip: labels.title,
                icon: const Icon(Icons.beach_access_rounded, size: 20),
                onPressed: openVacations,
              );
              if (rememberedTag == null) return vacationsButton;

              return Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Tooltip(
                    message: labels.resume(tag: rememberedTag.name),
                    child: ActionChip(
                      avatar: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: _tagLabel(rememberedTag.name),
                      onPressed: () => _setIndefiniteEnabled(true),
                    ),
                  ),
                  vacationsButton,
                ],
              );
            }

            return InputChip(
              avatar: Icon(
                currentTrip == null
                    ? Icons.beach_access_rounded
                    : Icons.event_available_outlined,
                size: 18,
              ),
              label: _tagLabel(label),
              tooltip: labels.title,
              onPressed: openVacations,
              deleteButtonTooltipMessage: currentTrip == null ? labels.stop : null,
              onDeleted: currentTrip == null
                  ? () => _setIndefiniteEnabled(false)
                  : null,
            );
          },
        );
      },
    );
  }
}
