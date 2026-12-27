extension DateTimeExtension on DateTime {
  /// As-of queries include their cutoff. For a [start, end) period both
  /// balances use the preceding instant at SQLite julianday precision.
  DateTime get balanceBeforeBoundary =>
      subtract(const Duration(milliseconds: 1));

  DateTime justDay({
    int yearOffset = 0,
    int monthOffset = 0,
    int dayOffset = 0,
  }) {
    return DateTime(year + yearOffset, month + monthOffset, day + dayOffset);
  }

  /// Sample local midnights even on 23- and 25-hour days. The last point
  /// always uses the exact report boundary.
  List<DateTime> balanceDatesUntil(DateTime end, {int maxIntervals = 100}) {
    final step = (end.dayDifference(this) / maxIntervals).ceil().clamp(1, 3650);
    final dates = <DateTime>[];
    for (
      var day = justDay();
      day.isBefore(end);
      day = day.justDay(dayOffset: step)
    ) {
      dates.add(day);
    }
    dates.add(end);
    return dates;
  }

  DateTime firstDayOfMonth() {
    return DateTime(year, month, 1);
  }

  int dayDifference(DateTime date, {bool withHourCount = false}) {
    if (withHourCount) {
      return difference(date).inDays;
    }

    final from = date.justDay();
    final to = justDay();

    return (to.difference(from).inHours / 24).round();
  }
}
