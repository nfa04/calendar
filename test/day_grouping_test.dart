// Counting days by calendar date across the spring clock change. Run with
// TZ=Europe/Zurich to exercise the 23-hour day (other zones pass trivially):
//   TZ=Europe/Zurich flutter test test/day_grouping_test.dart
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/export/pdf_export.dart';
import 'package:calendar_masha/week_spread.dart';
import 'package:flutter_test/flutter_test.dart';

CalendarEvent _ev(String id, DateTime s, DateTime e) =>
    CalendarEvent(id: id, calendarId: 'c', title: id, start: s, end: e);

void main() {
  test('the week of the spring clock change has 7 days and Sunday keeps its event', () {
    final monday = DateTime(2026, 3, 23);
    final next = DateTime(2026, 3, 30);
    final days = calendarDaysBetween(monday, next);
    expect(days, 7);
    final sunday = _ev('sun', DateTime(2026, 3, 29, 10), DateTime(2026, 3, 29, 11));
    final grouped = groupEventsByDay(monday, days, [sunday]);
    expect(grouped.length, 7);
    expect(grouped.values.last, [sunday], reason: 'Sunday the 29th is the 7th day');
    expect(grouped.values.take(6).every((l) => l.isEmpty), isTrue);
  });

  test('a month slide range across the clock change reaches its last day', () {
    final first = DateTime(2026, 3);
    final days = calendarDaysBetween(first, DateTime(2026, 5));
    expect(days, 61);
    final late = _ev('late', DateTime(2026, 4, 30, 23), DateTime(2026, 4, 30, 23, 30));
    final grouped = groupEventsByDay(first, days, [late]);
    expect(grouped.values.last, [late]);
  });

  test('a year range across the clock changes counts every day', () {
    expect(calendarDaysBetween(DateTime(2026), DateTime(2027)), 365);
    expect(calendarDaysBetween(DateTime(2027), DateTime(2029)), 365 + 366);
  });
}
