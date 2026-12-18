import 'package:monekin/core/extensions/date.extensions.dart';
import 'package:monekin/core/models/tags/tag.dart';

class Vacation {
  const Vacation({
    required this.tag,
    required this.startDate,
    required this.endDate,
  });

  final Tag tag;
  final DateTime startDate;
  final DateTime endDate;

  String get id => tag.id;
  String get name => tag.name;

  bool includesDate(DateTime date) {
    final day = date.toLocal().justDay();
    return !day.isBefore(startDate) && !day.isAfter(endDate);
  }
}
