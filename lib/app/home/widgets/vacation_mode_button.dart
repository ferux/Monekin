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
    TagService.instance.watchVacationTag(),
    (vacations, tag) => (vacations: vacations, indefiniteTag: tag),
  );

  @override
  void dispose() {
    _today.dispose();
    super.dispose();
  }

  Future<void> _stopIndefiniteMode() async {
    final labels = Translations.of(context).vacation;
    try {
      await TagService.instance.setVacationTag(null);
    } catch (_) {
      if (mounted) MonekinSnackbar.error(SnackbarParams(labels.update_error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    void openVacations() => RouteUtils.pushRoute(const VacationsPage());

    return StreamBuilder<({List<Vacation> vacations, Tag? indefiniteTag})>(
      stream: _vacationModes,
      builder: (context, snapshot) {
        final modes = snapshot.data;
        return ValueListenableBuilder<DateTime>(
          valueListenable: _today,
          builder: (context, today, _) {
            final currentTrip = modes?.vacations
                .where((trip) => trip.includesDate(today))
                .firstOrNull;
            final label = currentTrip?.name ?? modes?.indefiniteTag?.name;
            if (label == null) {
              return IconButton.filledTonal(
                tooltip: labels.title,
                icon: const Icon(Icons.beach_access_rounded, size: 20),
                onPressed: openVacations,
              );
            }

            return InputChip(
              avatar: Icon(
                currentTrip == null
                    ? Icons.beach_access_rounded
                    : Icons.event_available_outlined,
                size: 18,
              ),
              label: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.22,
                ),
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              tooltip: labels.title,
              onPressed: openVacations,
              deleteButtonTooltipMessage: currentTrip == null ? labels.stop : null,
              onDeleted: currentTrip == null ? _stopIndefiniteMode : null,
            );
          },
        );
      },
    );
  }
}
