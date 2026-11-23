import '../calendar/models.dart';
import '../l10n.dart';

/// One notification to show: a reminder of an event, at a set time.
class DueReminder {
  const DueReminder({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    required this.day,
  });

  /// Stable for the same reminder of the same event (occurrence), so it can
  /// be replaced, and remembered once shown.
  final int id;
  final DateTime at;
  final String title, body;

  /// The event's day, opened when the notification is tapped.
  final DateTime day;

  /// [day] as `yyyy-mm-dd`, the notification's payload.
  String get payload =>
      '${day.year}-${_two(day.month)}-${_two(day.day)}';
}

/// What every platform reminds of, so they all behave the same.
class ReminderRules {
  /// How far ahead reminders are scheduled.
  static const horizon = Duration(days: 14);

  /// A reminder that came due while it could not be shown (the app closed
  /// where only the open app reminds, say) is still shown this late.
  static const grace = Duration(minutes: 15);

  /// iOS keeps 64 waiting notifications; a few are left for anything else.
  /// The same cap everywhere, so all devices remind of the same events.
  static const maxScheduled = 60;
}

/// The reminders of [events] that are still to come within
/// [ReminderRules.horizon] (at most [ReminderRules.maxScheduled]), soonest
/// first, plus those due in the last [ReminderRules.grace] that are not in
/// [delivered]. An event with the calendar's default reminders (`null`)
/// gets its calendar's [defaults], if known.
List<DueReminder> planReminders(
  Iterable<CalendarEvent> events, {
  required DateTime now,
  Set<int> delivered = const {},
  Map<String, List<Duration>> defaults = const {},
}) {
  final missed = <DueReminder>[];
  final coming = <DueReminder>[];
  final seen = <int>{};
  final end = now.add(ReminderRules.horizon);
  final missedSince = now.subtract(ReminderRules.grace);
  for (final e in events) {
    for (final before
        in e.extras.reminders ?? defaults[e.calendarId] ?? const <Duration>[]) {
      final at = e.start.subtract(before);
      if (at.isAfter(end) || !at.isAfter(missedSince)) continue;
      // Occurrences of a repeating CalDAV event share an id; the start
      // tells them apart.
      final id = reminderId('${e.id}|${e.start.millisecondsSinceEpoch}|${before.inMinutes}');
      if (!seen.add(id)) continue;
      final isPast = !at.isAfter(now);
      if (isPast && delivered.contains(id)) continue;
      final r = DueReminder(
        id: id,
        at: at,
        title: e.title.trim().isEmpty ? tr('(No title)') : e.title.trim(),
        body: reminderBody(e, now),
        day: DateTime(e.start.year, e.start.month, e.start.day),
      );
      (isPast ? missed : coming).add(r);
    }
  }
  int byTime(DueReminder a, DueReminder b) => a.at.compareTo(b.at);
  missed.sort(byTime);
  coming.sort(byTime);
  return [...missed, ...coming.take(ReminderRules.maxScheduled)];
}

/// "Tomorrow, 14:30 · Café Rose", "Today, all day".
String reminderBody(CalendarEvent e, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(e.start.year, e.start.month, e.start.day);
  // Whole days apart, also across a daylight-saving change.
  final days = DateTime.utc(day.year, day.month, day.day)
      .difference(DateTime.utc(today.year, today.month, today.day))
      .inDays;
  final when = switch (days) {
    0 => tr('Today'),
    1 => tr('Tomorrow'),
    _ => '${dayNames[e.start.weekday - 1]}, ${monthDay(e.start)}',
  };
  final time = e.isAllDay ? tr('all day') : '${_two(e.start.hour)}:${_two(e.start.minute)}';
  final place = e.location?.trim() ?? '';
  return [
    '$when, $time',
    if (place.isNotEmpty) place,
  ].join(' · ');
}

/// A stable 31-bit id for [key] (FNV-1a).
int reminderId(String key) {
  var h = 0x811c9dc5;
  for (final c in key.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xffffffff;
  }
  return h & 0x7fffffff;
}

String _two(int n) => n.toString().padLeft(2, '0');
