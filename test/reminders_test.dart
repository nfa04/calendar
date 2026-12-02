import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/reminders/delivery.dart';
import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/reminders.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

CalendarEvent _event(
  String id,
  DateTime start, {
  String calendarId = 'caldav:home',
  List<Duration>? reminders = const [Duration(minutes: 10)],
  String title = 'Tea',
  bool allDay = false,
  String? location,
}) =>
    CalendarEvent(
      id: id,
      calendarId: calendarId,
      title: title,
      start: start,
      end: start.add(const Duration(hours: 1)),
      isAllDay: allDay,
      location: location,
      extras: EventExtras(reminders: reminders),
    );

void main() {
  setUp(() => L10n.setLocale(const Locale('en')));

  // Monday 23 November 2026, 12:00.
  final now = DateTime(2026, 11, 23, 12);

  group('planReminders', () {
    test('a reminder before the start, with the event as text', () {
      final due = planReminders(
          [_event('a', DateTime(2026, 11, 23, 14, 30), location: 'Café Rose')],
          now: now);
      expect(due, hasLength(1));
      expect(due.single.at, DateTime(2026, 11, 23, 14, 20));
      expect(due.single.title, 'Tea');
      expect(due.single.body, 'Today, 14:30 · Café Rose');
      expect(due.single.payload, '2026-11-23');
    });

    test('tomorrow, later days and all-day events', () {
      final due = planReminders([
        _event('a', DateTime(2026, 11, 24, 9)),
        _event('b', DateTime(2026, 11, 26, 9)),
        _event('c', DateTime(2026, 11, 25), allDay: true,
            reminders: const [Duration(hours: 3)]),
      ], now: now);
      expect(due.map((r) => r.body), [
        'Tomorrow, 09:00',
        'Wednesday, November 25, all day',
        'Thursday, November 26, 09:00',
      ]);
    });

    test('every reminder of an event; none for default or no reminders', () {
      final due = planReminders([
        _event('a', DateTime(2026, 11, 24, 9),
            reminders: const [Duration(minutes: 10), Duration(days: 1)]),
        _event('b', DateTime(2026, 11, 24, 9), reminders: null), // default
        _event('c', DateTime(2026, 11, 24, 9), reminders: const []),
      ], now: now);
      // The day-before one was due at 09:00 today, too long ago.
      expect(due.map((r) => r.at), [DateTime(2026, 11, 24, 8, 50)]);
    });

    test('nothing beyond the horizon', () {
      final due = planReminders([
        _event('a', now.add(ReminderRules.horizon + const Duration(hours: 1))),
        _event('b', now.add(ReminderRules.horizon - const Duration(hours: 1))),
      ], now: now);
      expect(due, hasLength(1));
      expect(due.single.at,
          now.add(ReminderRules.horizon - const Duration(hours: 1, minutes: 10)));
    });

    test('at most maxScheduled to come, soonest first', () {
      final events = [
        for (var i = 0; i < 100; i++)
          _event('e$i', now.add(Duration(hours: 100 - i))),
      ];
      final due = planReminders(events, now: now);
      expect(due, hasLength(ReminderRules.maxScheduled));
      for (var i = 1; i < due.length; i++) {
        expect(due[i].at.isAfter(due[i - 1].at), isTrue);
      }
      expect(due.first.at, now.add(const Duration(hours: 1, minutes: -10)));
    });

    test('occurrences of a repeating event are told apart', () {
      final due = planReminders([
        _event('series', DateTime(2026, 11, 24, 9)),
        _event('series', DateTime(2026, 11, 25, 9)),
        _event('series', DateTime(2026, 11, 25, 9)), // the same one twice
      ], now: now);
      expect(due, hasLength(2));
      expect(due[0].id, isNot(due[1].id));
    });

    test('ids stay the same from plan to plan', () {
      final e = _event('a', DateTime(2026, 11, 24, 9));
      expect(planReminders([e], now: now).single.id,
          planReminders([e], now: now.add(const Duration(hours: 2))).single.id);
    });

    test('a missed reminder within the grace time comes first, once', () {
      final missed = _event('m', now.add(const Duration(minutes: 5))); // due 5 min ago
      final old = _event('o', now.subtract(const Duration(minutes: 30)));
      final later = _event('l', now.add(const Duration(hours: 2)));
      final due = planReminders([later, missed, old], now: now);
      expect(due.map((r) => r.at), [
        now.subtract(const Duration(minutes: 5)),
        now.add(const Duration(hours: 1, minutes: 50)),
      ]);
      final again = planReminders([later, missed, old],
          now: now, delivered: {due.first.id});
      expect(again, hasLength(1));
      expect(again.single.at.isAfter(now), isTrue);
    });

    test('a reminder to come is planned even if marked delivered', () {
      // Delivered only counts for the past: an event moved later reminds
      // again.
      final e = _event('a', now.add(const Duration(hours: 1)));
      final id = planReminders([e], now: now).single.id;
      expect(planReminders([e], now: now, delivered: {id}), hasLength(1));
    });

    test('untitled events get a title', () {
      final due = planReminders(
          [_event('a', now.add(const Duration(hours: 1)), title: '  ')], now: now);
      expect(due.single.title, '(No title)');
    });

    test('in German', () {
      L10n.setLocale(const Locale('de'));
      final due = planReminders([
        _event('a', DateTime(2026, 11, 24, 9)),
        _event('b', DateTime(2026, 11, 25), allDay: true,
            reminders: const [Duration(hours: 1)]),
      ], now: now);
      expect(due.map((r) => r.body), ['Morgen, 09:00', 'Mittwoch, 25. November, ganztägig']);
    });
  });

  group('InAppTimer', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    DueReminder r(int id, DateTime at) => DueReminder(
        id: id, at: at, title: 't$id', body: '', day: DateTime(at.year, at.month, at.day));

    test('shows each reminder at its time, in order', () async {
      final shown = <int>[];
      final t = InAppTimer(NotificationPlugin.instance,
          onShown: (x) => shown.add(x.id), showWith: (_) async {});
      final soon = DateTime.now();
      await t.replaceAll([
        r(2, soon.add(const Duration(milliseconds: 120))),
        r(1, soon.add(const Duration(milliseconds: 40))),
        r(3, soon.add(const Duration(hours: 1))),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(shown, [1]);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(shown, [1, 2]);
      await t.cancelAll();
    });

    test('a new plan replaces the old one; cancelAll stops it', () async {
      final shown = <int>[];
      final t = InAppTimer(NotificationPlugin.instance,
          onShown: (x) => shown.add(x.id), showWith: (_) async {});
      final soon = DateTime.now();
      await t.replaceAll([r(1, soon.add(const Duration(milliseconds: 50)))]);
      await t.replaceAll([r(2, soon.add(const Duration(milliseconds: 60)))]);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(shown, [2]);
      await t.replaceAll([r(3, DateTime.now().add(const Duration(milliseconds: 40)))]);
      await t.cancelAll();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(shown, [2]);
    });
  });

  group('Reminders', () {
    late _FakeDelivery d;
    late List<CalendarEvent> events;
    late List<CalendarInfo> calendars;
    late Reminders reminders;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      events = [];
      calendars = [];
      d = _FakeDelivery();
      reminders = Reminders.withSources(
        delivery: d,
        events: (_, _) async => (events, calendars),
        debounce: const Duration(milliseconds: 20),
      );
    });

    // Due [minutes] from now (negative: that long ago).
    CalendarEvent dueIn(String id, int minutes) => _event(
        id, DateTime.now().add(Duration(minutes: minutes + 10)));

    test('hands the coming reminders over', () async {
      events = [dueIn('a', 30), dueIn('b', 60)];
      await reminders.reschedule();
      expect(d.waiting.map((r) => r.title), ['Tea', 'Tea']);
      expect(d.shown, isEmpty);
    });

    test('a missed reminder is shown once, not again on the next plan', () async {
      d.closed = false; // like Windows and the web
      events = [dueIn('m', -5), dueIn('later', 60)];
      await reminders.reschedule();
      expect(d.shown, hasLength(1));
      expect(d.waiting, hasLength(1));
      await reminders.reschedule();
      expect(d.shown, hasLength(1));
    });

    test('a handed-over reminder that was lost (session ended) is caught up', () async {
      // Planned while it was still to come …
      final e = dueIn('a', -5);
      final r = planReminders([e], now: DateTime.now().subtract(const Duration(minutes: 10))).single;
      d.closed = true;
      d.lost = {r.id};
      await _handOver(r);
      events = [e];
      await reminders.reschedule();
      // … and never shown, as the session ended: shown now.
      expect(d.shown.map((x) => x.id), [r.id]);
    });

    test('a handed-over reminder the system showed is not caught up', () async {
      final e = dueIn('a', -5);
      final r = planReminders([e], now: DateTime.now().subtract(const Duration(minutes: 10))).single;
      d.closed = true;
      await _handOver(r);
      events = [e];
      await reminders.reschedule();
      expect(d.shown, isEmpty);
    });

    test('each source reminds from this app or its own app', () async {
      events = [
        dueIn('dav', 30),
        _event('goo', DateTime.now().add(const Duration(minutes: 50)),
            calendarId: 'google:me@example.org', title: 'Google'),
        _event('dev', DateTime.now().add(const Duration(minutes: 70)),
            calendarId: '42', title: 'Device'),
      ];
      // By default the accounts remind from here, the device's calendars
      // from the system's Calendar app.
      await reminders.reschedule();
      expect(d.waiting.map((r) => r.title), ['Tea', 'Google']);

      await reminders.setFromApp('google', false);
      await reminders.setFromApp(ReminderSource.device, true);
      expect(d.waiting.map((r) => r.title), ['Tea', 'Device']);

      await reminders.setFromApp('caldav', false);
      await reminders.setFromApp(ReminderSource.device, false);
      expect(d.waiting, isEmpty);
    });

    test("events with the calendar's default reminders get its defaults", () async {
      calendars = [
        const CalendarInfo(
            id: 'google:work',
            name: 'Work',
            defaultReminders: [Duration(minutes: 30)]),
      ];
      final start = DateTime.now().add(const Duration(hours: 2));
      events = [
        _event('d', start, calendarId: 'google:work', reminders: null),
        _event('own', start, calendarId: 'google:work', reminders: const [Duration(minutes: 5)]),
        _event('none', start, calendarId: 'google:work', reminders: const []),
        _event('nodefaults', start, calendarId: 'google:other', reminders: null),
      ];
      await reminders.reschedule();
      expect(d.waiting.map((r) => start.difference(r.at)),
          [const Duration(minutes: 30), const Duration(minutes: 5)]);
    });

    test('a burst of changes is planned once', () async {
      events = [dueIn('a', 30)];
      reminders.changed();
      reminders.changed();
      reminders.changed();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(d.replaced, 1);
    });
  });
}

/// Records [r] as handed over to a delivery that shows reminders by itself,
/// the way an earlier plan would have.
Future<void> _handOver(DueReminder r) async {
  final p = await SharedPreferences.getInstance();
  await p.setString('reminder_ledger',
      '{"s":{},"h":{"${r.id}":${r.at.millisecondsSinceEpoch}}}');
}

class _FakeDelivery implements ReminderDelivery {
  bool closed = true;
  Set<int> lost = {};
  List<DueReminder> waiting = [];
  var added = 0;
  final shown = <DueReminder>[];
  var replaced = 0;

  @override
  bool get firesWhenClosed => closed;

  @override
  Future<void> replaceAll(List<DueReminder> coming) async {
    replaced++;
    waiting = coming;
  }

  @override
  Future<void> addAll(List<DueReminder> coming) async {
    added++;
    waiting = [
      ...waiting.where((w) => !coming.any((c) => c.id == w.id)),
      ...coming,
    ];
  }

  @override
  Future<void> cancelAll() async => waiting = [];

  @override
  Future<void> show(DueReminder r) async => shown.add(r);

  @override
  Future<void> test(DueReminder r) async {}

  @override
  Future<bool> wasShown(int id) async => !lost.contains(id);
}
