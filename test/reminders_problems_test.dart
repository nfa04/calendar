import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/export/pdf_export.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/reminders/background_task.dart';
import 'package:calendar_masha/reminders/delivery.dart';
import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/reminders.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for Android's notification plugin under [NotificationPlugin]
/// (which can't be replaced itself): counts asking and looking.
class _FakeAndroid extends AndroidFlutterLocalNotificationsPlugin {
  var requests = 0, looks = 0;
  bool allowed = false;
  @override
  Future<bool?> requestNotificationsPermission() async {
    requests++;
    return allowed;
  }

  @override
  Future<bool?> areNotificationsEnabled() async {
    looks++;
    return allowed;
  }
}

/// Stands in for the system's periodic task.
class _Task implements BackgroundTask {
  var registered = 0, cancelled = 0;
  @override
  Future<void> register() async => registered++;
  @override
  Future<void> cancel() async => cancelled++;
}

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
  group('permission after a denial', () {
    late _FakeAndroid android;
    late _Task task;
    late Reminders app; // plans from the calendars, so it asks
    var device = <CalendarEvent>[];

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      android = _FakeAndroid();
      task = _Task();
      FlutterLocalNotificationsPlatform.instance = android;
      SharedPreferences.setMockInitialValues({'reminders_from_app_device': true});
      device = [];
      // events: null is the app's own path (the one that asks); only the
      // read of the calendars after the asking is replaced.
      app = Reminders.withSources(
        delivery: d,
        events: null,
        inAppRead: (_, _) async => (device, <CalendarInfo>[], false),
        backgroundTask: task,
      );
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    bool denied() => ProblemCenter.instance.active.any((p) => p.id == 'reminders-permission');

    test('the first plan asks once and is told no; later plans only look', () async {
      await app.reschedule();
      expect(android.requests, 1);
      expect(android.looks, 0);
      expect(denied(), isTrue);
      for (var i = 0; i < 4; i++) {
        await app.reschedule(); // hourly ticks and event changes
      }
      expect(android.requests, 1, reason: 'asking again may pop the system dialog');
      expect(android.looks, 4);
      expect(denied(), isTrue);
    });

    test('allowed later in the system settings clears the problem', () async {
      final start = DateTime.now().add(const Duration(days: 1));
      device = [
        CalendarEvent(
          id: 'tea',
          calendarId: 'device:1',
          title: 'Tea',
          start: start,
          end: start.add(const Duration(hours: 1)),
          extras: const EventExtras(reminders: [Duration(minutes: 10)]),
        ),
      ];
      await app.reschedule();
      expect(denied(), isTrue);
      // The plan is still handed over while denied (the system just doesn't
      // show it); what must not happen is a reminder shown by this app.
      expect(d.shown, isEmpty);
      d.waiting = [];
      android.allowed = true;
      await app.reschedule();
      expect(android.requests, 1);
      expect(denied(), isFalse);
      expect(d.waiting, hasLength(1), reason: 'planned again once allowed');
      expect(d.waiting.single.at, start.subtract(const Duration(minutes: 10)));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('reminder_permission_denied'), isFalse);
      // Allowed now: it is not looked at again.
      final looks = android.looks;
      await app.reschedule();
      expect(android.looks, looks);
    });

    test('turning reminders on and the test reminder still ask', () async {
      await app.reschedule();
      expect(android.requests, 1);
      await app.setFromApp('device', true);
      expect(android.requests, 2);
      expect(await app.sendTest(), isFalse); // still denied
      expect(android.requests, 3);
      android.allowed = true;
      expect(await app.sendTest(), isTrue);
      expect(android.requests, 4);
      expect(denied(), isFalse);
    });

    test('the background task comes and goes with the reminders', () async {
      await app.setFromApp('device', true);
      expect((task.registered, task.cancelled), (1, 0));
      await app.setFromApp('device', false);
      expect((task.registered, task.cancelled), (1, 1));
    });
  });
}
