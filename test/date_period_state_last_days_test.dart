import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/models/date-utils/date_period.dart';
import 'package:monekin/core/models/date-utils/date_period_state.dart';

void main() {
  group('DatePeriodState lastDays', () {
    test(
      'end bound is the start of tomorrow, so it includes the rest of today',
      () {
        const period = DatePeriodState(datePeriod: DatePeriod.lastDays(30));

        final now = DateTime.now();
        final startOfTomorrow = DateTime(now.year, now.month, now.day + 1);

        expect(period.endDate, startOfTomorrow);
        expect(period.startDate, DateTime(now.year, now.month, now.day - 29));

        // A transaction created a few seconds after the period was computed
        // must still fall inside the range.
        final later = now.add(const Duration(seconds: 30));
        expect(later.isBefore(period.endDate!), isTrue);
      },
    );

    test('previous period ends exactly where the current one starts', () {
      const period = DatePeriodState(datePeriod: DatePeriod.lastDays(7));

      final (prevStart, prevEnd) = period.getPrevDates();

      expect(prevEnd, period.startDate);
      final start = period.startDate!;
      expect(prevStart, DateTime(start.year, start.month, start.day - 7));
    });

    test(
      'three-day windows meet at midnight across daylight saving changes',
      () {
        const period = DatePeriodState(datePeriod: DatePeriod.lastDays(3));
        final now = DateTime.now();
        final tomorrow = DateTime.utc(now.year, now.month, now.day + 1);
        for (final change in [
          DateTime.utc(2026, 3, 9),
          DateTime.utc(2026, 11, 2),
        ]) {
          final offset = (change.difference(tomorrow).inDays / 3).ceil();
          final (start, end) = period.getDates(periodModifier: offset);
          final boundary = end!;
          expect(
            start,
            DateTime(boundary.year, boundary.month, boundary.day - 3),
          );
          expect(period.getDates(periodModifier: offset - 1).$2, start);
        }
      },
    );
  });
}
