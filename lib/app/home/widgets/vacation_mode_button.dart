import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/app/vacations/vacations.page.dart';
import 'package:monekin/core/database/services/tags/tags_service.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/presentation/helpers/snackbar.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationModeButton extends StatefulWidget {
  const VacationModeButton({super.key, this.clock = DateTime.now});

  final DateTime Function() clock;

  @override
  State<VacationModeButton> createState() => _VacationModeButtonState();
}

class _VacationModeButtonState extends State<VacationModeButton> {
  late final _today = VacationDay(clock: widget.clock);
  final _vacationModes = VacationService.instance.watchSchedule();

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
    void openVacations() =>
        RouteUtils.pushRoute(VacationsPage(clock: widget.clock));

    return StreamBuilder<VacationSchedule>(
      stream: _vacationModes,
      builder: (context, snapshot) {
        final modes = snapshot.data;
        return ValueListenableBuilder<DateTime>(
          valueListenable: _today,
          builder: (context, today, _) {
            final active = modes?.activeAt(today);
            final label = active?.tag?.name;
            if (label == null) {
              return IconButton.filledTonal(
                tooltip: labels.title,
                icon: const Icon(Icons.beach_access_rounded, size: 20),
                onPressed: openVacations,
              );
            }

            final inTrip = active!.trips.isNotEmpty;
            return InputChip(
              avatar: Icon(
                inTrip
                    ? Icons.event_available_outlined
                    : Icons.beach_access_rounded,
                size: 18,
              ),
              label: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.22,
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              tooltip: labels.title,
              onPressed: openVacations,
              deleteButtonTooltipMessage: inTrip ? null : labels.stop,
              onDeleted: inTrip ? null : _stopIndefiniteMode,
            );
          },
        );
      },
    );
  }
}
