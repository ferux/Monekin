import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/page_framework.dart';
import 'package:monekin/app/vacations/widgets/indefinite_vacation_control.dart';
import 'package:monekin/app/vacations/vacation_day.dart';
import 'package:monekin/app/vacations/vacation_details.page.dart';
import 'package:monekin/app/vacations/vacation_form.page.dart';
import 'package:monekin/core/database/services/vacation/vacation_service.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/core/routes/route_utils.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

class VacationsPage extends StatefulWidget {
  const VacationsPage({super.key, this.clock = DateTime.now});

  final DateTime Function() clock;

  @override
  State<VacationsPage> createState() => _VacationsPageState();
}

class _VacationsPageState extends State<VacationsPage> {
  late final _today = VacationDay(clock: widget.clock);
  final _vacations = VacationService.instance.watchSchedule();

  @override
  void dispose() {
    _today.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).vacation;
    return PageFramework(
      title: labels.trips_title,
      icon: const Icon(Icons.beach_access_rounded),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: Text(labels.add_trip),
        onPressed: () =>
            RouteUtils.showResponsiveForm(const VacationFormPage()),
      ),
      body: StreamBuilder<VacationSchedule>(
        stream: _vacations,
        builder: (context, snapshot) {
          final trips = snapshot.data?.trips ?? const <Vacation>[];
          return ValueListenableBuilder<DateTime>(
            valueListenable: _today,
            builder: (context, today, _) {
              final current =
                  snapshot.data?.activeAt(today).trips ?? const <Vacation>[];
              final upcoming =
                  trips.where((trip) => trip.startDate.isAfter(today)).toList()
                    ..sort((a, b) => a.startDate.compareTo(b.startDate));
              final past =
                  trips.where((trip) => trip.endDate.isBefore(today)).toList()
                    ..sort((a, b) => b.endDate.compareTo(a.endDate));

              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                    children: [
                      IndefiniteVacationControl(isPaused: current.isNotEmpty),
                      const SizedBox(height: 16),
                      if (snapshot.hasError)
                        Text(labels.read_error)
                      else if (!snapshot.hasData)
                        const LinearProgressIndicator()
                      else if (trips.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(labels.no_trips),
                        )
                      else ...[
                        _TripSection(title: labels.ongoing, trips: current),
                        _TripSection(title: labels.upcoming, trips: upcoming),
                        _TripSection(title: labels.past, trips: past),
                      ],
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _TripSection extends StatelessWidget {
  const _TripSection({required this.title, required this.trips});

  final String title;
  final Iterable<Vacation> trips;

  @override
  Widget build(BuildContext context) {
    if (trips.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        for (final trip in trips)
          Card(
            child: ListTile(
              leading: trip.tag.displayIcon(),
              title: Text(trip.name),
              subtitle: Text(formatVacationDates(context, trip)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  RouteUtils.pushRoute(VacationDetailsPage(trip: trip)),
            ),
          ),
      ],
    );
  }
}
