import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/models/vacation/vacation.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

String formatVacationDates(BuildContext context, Vacation trip) {
  final start = formatVacationDate(trip.startDate);
  if (DateUtils.isSameDay(trip.startDate, trip.endDate)) return start;

  final end = formatVacationDate(trip.endDate);
  return Translations.of(context).vacation.date_range(start: start, end: end);
}

String formatVacationDate(DateTime date) =>
    DateFormat.yMMMd().format(date.toLocal());

class VacationDay extends ValueNotifier<DateTime> {
  VacationDay({this.clock = DateTime.now})
    : super(DateUtils.dateOnly(clock().toLocal())) {
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  final DateTime Function() clock;
  late final AppLifecycleListener _lifecycle;
  Timer? _midnight;

  void _refresh() {
    _midnight?.cancel();
    final now = clock().toLocal();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    value = DateUtils.dateOnly(now);
    _midnight = Timer(tomorrow.difference(now), _refresh);
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }
}
