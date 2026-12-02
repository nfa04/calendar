import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/export/pdf_export.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/reminders/delivery.dart';
import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/reminders.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Delivery implements ReminderDelivery {
  bool failShow = false;
  List<DueReminder> waiting = [];
  var added = 0;
  final shown = <DueReminder>[];
  var replaced = 0;
  @override
  bool get firesWhenClosed => false;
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
  Future<void> show(DueReminder r) async {
    if (failShow) throw StateError('no notification service');
    shown.add(r);
  }

  @override
  Future<void> test(DueReminder r) async {}
  @override
  Future<bool> wasShown(int id) async => false;
}

CalendarEvent _due(String id, int minutesAgo) {
  final start = DateTime.now().add(Duration(minutes: 10 - minutesAgo));
  return CalendarEvent(
    id: id,
    calendarId: 'caldav:home',
    title: 'Tea',
    start: start,
    end: start.add(const Duration(hours: 1)),
    extras: const EventExtras(reminders: [Duration(minutes: 10)]),
  );
}

void main() {
  late _Delivery d;
  late List<CalendarEvent> events;
  late bool failed;
  late Reminders reminders;

  setUp(() {
    L10n.setLocale(const Locale('en'));
    ProblemCenter.instance.reset();
    SharedPreferences.setMockInitialValues({});
    d = _Delivery();
    events = [];
    failed = false;
    reminders = Reminders.withSources(
      delivery: d,
      events: (_, _) async => (events, <CalendarInfo>[]),
      readFailed: () => failed,
    );
  });

  test('a reminder that failed to show is not marked shown, and is reported', () async {
    events = [_due('a', 2)];
    d.failShow = true;
    await reminders.reschedule();
    expect(d.shown, isEmpty);
    expect(ProblemCenter.instance.active.map((p) => p.id), contains('reminders-show'));
    // The next plan tries again, and clears the problem.
    d.failShow = false;
    await reminders.reschedule();
    expect(d.shown, hasLength(1));
    expect(ProblemCenter.instance.active.map((p) => p.id), isNot(contains('reminders-show')));
  });

  test('a corrupt ledger is reset, noted, and planning goes on', () async {
    SharedPreferences.setMockInitialValues({'reminder_ledger': 'not json {'});
    events = [_due('a', 2)];
    await reminders.reschedule();
    expect(d.shown, hasLength(1));
    expect(ProblemCenter.instance.active.map((p) => p.id), contains('reminders-ledger'));
    // The next plan reads the repaired record: nothing shown twice.
    await reminders.reschedule();
    expect(d.shown, hasLength(1));
  });

  test('a planning error is reported, not only printed', () async {
    reminders = Reminders.withSources(
      delivery: d,
      events: (_, _) async => throw StateError('boom'),
    );
    await reminders.reschedule();
    final p = ProblemCenter.instance.active.single;
    expect(p.id, 'reminders-plan');
    expect(p.source, 'reminders');
  });

  test('D2: reminders waiting are not cancelled when the read failed', () async {
    events = [
      CalendarEvent(
        id: 'x',
        calendarId: 'caldav:home',
        title: 'Later',
        start: DateTime.now().add(const Duration(days: 1)),
        end: DateTime.now().add(const Duration(days: 1, hours: 1)),
        extras: const EventExtras(reminders: [Duration(minutes: 10)]),
      )
    ];
    await reminders.reschedule();
    expect(d.replaced, 1);
    expect(d.waiting, hasLength(1));
    failed = true;
    events = []; // the saved copy doesn't cover that day
    await reminders.reschedule();
    expect(d.replaced, 1, reason: 'not replaced while the read failed');
    expect(d.waiting, hasLength(1));
    failed = false;
    await reminders.reschedule();
    expect(d.replaced, 2);
    expect(d.waiting, isEmpty);
  });

  test('a failing calendar does not stop new reminders being scheduled', () async {
    CalendarEvent later(String id, int days) => CalendarEvent(
          id: id,
          calendarId: 'caldav:home',
          title: id,
          start: DateTime.now().add(Duration(days: days)),
          end: DateTime.now().add(Duration(days: days, hours: 1)),
          extras: const EventExtras(reminders: [Duration(minutes: 10)]),
        );
    final old = later('old', 1); // one instance: the id holds the start
    events = [old];
    await reminders.reschedule();
    expect(d.waiting, hasLength(1));
    // Another calendar keeps failing, and a new event arrives meanwhile.
    failed = true;
    events = [old, later('new', 2)];
    await reminders.reschedule();
    expect(d.replaced, 1, reason: 'nothing waiting is cancelled');
    expect(d.added, 1);
    expect(d.waiting, hasLength(2), reason: 'the new reminder is handed over');
  });

  test('E1: days are counted by date across the spring clock change', () {
    // Under TZ=Europe/Zurich the week of 23 March 2026 has 167 hours.
    final from = DateTime(2026, 3, 23), to = DateTime(2026, 3, 30);
    expect(calendarDaysBetween(from, to), 7);
    expect(calendarDaysBetween(DateTime(2026), DateTime(2027)), 365);
  });
}
