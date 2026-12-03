import 'dart:io';

import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// An online calendar whose connection can be cut.
class _Server implements CalendarProvider {
  bool offline = false;
  final events = <String, CalendarEvent>{};
  final log = <String>[];
  var _n = 0;
  String? refuse; // an id the server will not change

  /// Titles of new events the server will refuse (not an offline error).
  final refuseTitles = <String>{};

  /// Runs in the middle of the next create (after the server stored it).
  Future<void> Function()? duringCreate;

  void _net() {
    if (offline) {
      throw const CalendarException('no network', offline: true, noConnection: true);
    }
  }

  /// Reads fail the way Google does when it is slow or busy; writes work.
  bool readTrouble = false;

  /// Calendars whose events can't be read; the others answer.
  Set<String> failing = {};

  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    _net();
    return const [
      CalendarInfo(id: 'g:ro', name: 'Holidays', readOnly: true),
      CalendarInfo(id: 'g:me@x', name: 'Me'),
    ];
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    _net();
    if (readTrouble) {
      throw const CalendarException('Google did not answer in time', offline: true);
    }
    final all = events.values
        .where((e) => e.start.isBefore(end) && e.end.isAfter(start))
        .toList();
    if (failing.isNotEmpty) {
      throw PartialReadException('Could not read Holidays',
          events: [for (final e in all) if (!failing.contains(e.calendarId)) e],
          failedCalendars: failing);
    }
    return all;
  }

  @override
  Future<String> createEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool isAllDay = false,
    String? description,
    String? location,
    String? calendarId,
    List<Attendee> attendees = const [],
    EventExtras extras = const EventExtras(),
  }) async {
    _net();
    if (refuseTitles.contains(title)) throw const CalendarException('forbidden');
    final id = 'e${++_n}';
    events[id] = CalendarEvent(
        id: id,
        calendarId: calendarId ?? 'g:me@x',
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description,
        extras: extras);
    log.add('create $title');
    final hook = duringCreate;
    duringCreate = null;
    await hook?.call();
    return id;
  }

  @override
  Future<void> updateEvent(CalendarEvent event,
      {String? title,
      DateTime? start,
      DateTime? end,
      bool? isAllDay,
      String? description,
      String? location,
      List<Attendee>? attendees,
      EventExtras? extras}) async {
    _net();
    if (event.id == refuse) throw const CalendarException('forbidden');
    final old = events[event.id]!;
    events[event.id] = CalendarEvent(
        id: old.id,
        calendarId: old.calendarId,
        title: title ?? old.title,
        start: start ?? old.start,
        end: end ?? old.end,
        extras: extras?.over(old.extras) ?? old.extras);
    log.add('update ${title ?? old.title}');
  }

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    _net();
    // Asking for one event is answered at once, and says when it is gone.
    return events[event.id] ??
        (throw const CalendarException('Could not read the event (server said 404).'));
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    _net();
    events.remove(event.id);
    log.add('delete ${event.title}');
  }
}

void main() {
  late _Server server;
  late PlannerStore store;
  late String account;
  final opened = <OfflineCalendar>[];

  OfflineCalendar open() {
    final c = OfflineCalendar(server,
        source: 'google', idPrefix: 'g:', account: () => account);
    opened.add(c);
    return c;
  }

  final mon = DateTime(2026, 11, 23), sun = DateTime(2026, 11, 30);
  Future<List<String>> titles(OfflineCalendar c) async =>
      (await c.listEvents(mon, sun)).map((e) => e.title).toList()..sort();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('offline_cal');
    addTearDown(() => deleteTempDir(dir));
    store = await PlannerStore.open(path: '${dir.path}/planner.db');
    CalendarOutbox.instance.attach(store);
    CalendarOutbox.instance.queued.value = 0;
    CalendarOutbox.instance.takeFailures();
    ProblemCenter.instance.reset();
    server = _Server();
    account = 'me@x';
  });

  tearDown(() async {
    for (final c in opened) {
      c.dispose();
    }
    opened.clear();
    await store.close();
  });

  test('events seen online are still there offline', () async {
    final c = open();
    await c.createEvent(
        title: 'Dentist', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
    expect(await titles(c), ['Dentist']);
    expect((await c.listCalendars()).map((x) => x.name), ['Holidays', 'Me']);

    server.offline = true;
    expect(await titles(c), ['Dentist']);
    expect((await c.listCalendars()).map((x) => x.name), ['Holidays', 'Me']);
    expect(c.warning, isNull, reason: 'being offline is not an error');
  });

  test('changes made offline wait, survive a restart and are sent in order', () async {
    final c = open();
    await c.createEvent(
        title: 'Old', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.listCalendars();
    final old = (await c.listEvents(mon, sun)).single;

    server.offline = true;
    final id = await c.createEvent(
        title: 'Lunch', start: DateTime(2026, 11, 24, 12), end: DateTime(2026, 11, 24, 13));
    expect(OfflineCalendar.isPendingId(id), isTrue);
    await c.updateEvent(old, title: 'Old, renamed');
    expect(await titles(c), ['Lunch', 'Old, renamed']);
    expect(CalendarOutbox.instance.queued.value, 2);

    // The pending event sits in the account's main calendar.
    final lunch = (await c.listEvents(mon, sun)).firstWhere((e) => e.id == id);
    expect(lunch.calendarId, 'g:me@x');
    // Editing it changes the waiting entry: one create goes out, not two.
    await c.updateEvent(lunch, title: 'Long lunch');
    expect(await titles(c), ['Long lunch', 'Old, renamed']);

    // The app is closed and opened again, still offline.
    c.dispose();
    CalendarOutbox.instance.queued.value = 0;
    final again = open();
    expect(await titles(again), ['Long lunch', 'Old, renamed']);
    expect(server.log, ['create Old']);

    server.offline = false;
    expect(await titles(again), ['Long lunch', 'Old, renamed']);
    expect(server.log, ['create Old', 'create Long lunch', 'update Old, renamed']);
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('reminders, repeat, busy/free and link made offline are kept and sent', () async {
    final c = open();
    await c.createEvent(
        title: 'Yoga', start: DateTime(2026, 11, 26, 18), end: DateTime(2026, 11, 26, 19));
    await c.listCalendars();
    final yoga = (await c.listEvents(mon, sun)).single;

    server.offline = true;
    const extras = EventExtras(
        reminders: [Duration(minutes: 10), Duration(hours: 1)],
        repeat: 'FREQ=WEEKLY',
        busy: false,
        url: 'https://yoga.example');
    await c.createEvent(
        title: 'Run',
        start: DateTime(2026, 11, 27, 7),
        end: DateTime(2026, 11, 27, 8),
        extras: extras);
    await c.updateEvent(yoga, extras: const EventExtras(busy: false, url: 'https://x.example'));

    // Shown as they will be, also after a restart.
    final c2 = open();
    final shown = {for (final e in await c2.listEvents(mon, sun)) e.title: e};
    expect(shown['Run']!.extras.repeat, 'FREQ=WEEKLY');
    expect(shown['Run']!.extras.reminders, [const Duration(minutes: 10), const Duration(hours: 1)]);
    expect(shown['Run']!.recurring, isTrue);
    expect(shown['Yoga']!.extras.busy, isFalse);
    expect(shown['Yoga']!.extras.url, 'https://x.example');

    server.offline = false;
    await c2.flush();
    final sent = {for (final e in server.events.values) e.title: e};
    expect(sent['Run']!.extras.url, 'https://yoga.example');
    expect(sent['Run']!.extras.busy, isFalse);
    expect(sent['Yoga']!.extras.busy, isFalse);
    expect(sent['Yoga']!.extras.url, 'https://x.example');
  });

  test('while changes wait, new ones queue behind them even when online', () async {
    final c = open();
    await c.createEvent(
        title: 'A', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    final a = (await c.listEvents(mon, sun)).single;
    server.offline = true;
    await c.updateEvent(a, title: 'B');
    server.offline = false;
    // Must not overtake the waiting rename to B.
    await c.updateEvent(a, title: 'C');
    await c.flush();
    expect(server.log, ['create A', 'update B', 'update C']);
    expect(server.events.values.single.title, 'C');
  });

  test('deleting an event created offline sends nothing', () async {
    final c = open();
    server.offline = true;
    await c.createEvent(
        title: 'Oops', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
    final e = (await c.listEvents(mon, sun)).single;
    await c.deleteEvent(e);
    expect(await titles(c), isEmpty);
    server.offline = false;
    await c.flush();
    expect(server.log, isEmpty);
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('a change the server refuses is dropped and reported', () async {
    final c = open();
    await c.createEvent(
        title: 'Shared', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.createEvent(
        title: 'Mine', start: DateTime(2026, 11, 26, 9), end: DateTime(2026, 11, 26, 10));
    final events = await c.listEvents(mon, sun);
    final shared = events.firstWhere((e) => e.title == 'Shared');
    final mine = events.firstWhere((e) => e.title == 'Mine');
    server.refuse = shared.id;
    server.offline = true;
    await c.updateEvent(shared, title: 'Shared 2');
    await c.deleteEvent(mine);
    server.offline = false;
    await c.flush();
    expect(server.log.last, 'delete Mine', reason: 'the refusal does not block the rest');
    final told = ProblemCenter.instance.active
        .where((p) => p.id.startsWith('calendar:failed:'))
        .single;
    expect(told.message, contains('Shared 2'));
    expect(await titles(c), ['Shared']);
  });

  test('another account does not see the previous one\'s events or changes', () async {
    final c = open();
    await c.createEvent(
        title: 'Private', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.listEvents(mon, sun);
    server.offline = true;
    await c.createEvent(
        title: 'Waiting', start: DateTime(2026, 11, 26, 9), end: DateTime(2026, 11, 26, 10));
    account = 'other@x';
    expect(await titles(c), isEmpty);
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('editing a waiting new event keeps the id chosen for it', () async {
    final c = open();
    server.offline = true;
    await c.createEvent(
        title: 'Lunch', start: DateTime(2026, 11, 24, 12), end: DateTime(2026, 11, 24, 13));
    final e = (await c.listEvents(mon, sun)).single;
    await c.updateEvent(e,
        title: 'Brunch', extras: const EventExtras(reminders: [Duration(minutes: 5)]));
    server.offline = false;
    await c.flush();
    final made = server.events.values.single;
    expect(made.title, 'Brunch');
    expect(made.extras.newId, isNotNull);
    expect(made.extras.reminders, [const Duration(minutes: 5)]);
  });

  test('a failed save of Try again keeps the refused change', () async {
    final c = open();
    await c.createEvent(
        title: 'Shared', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    final shared = (await c.listEvents(mon, sun)).single;
    server.refuse = shared.id;
    server.offline = true;
    await c.updateEvent(shared, title: 'Shared 2');
    server.offline = false;
    await c.flush();
    final id = ProblemCenter.instance.active
        .firstWhere((p) => p.id.startsWith('calendar:failed:'))
        .id;
    await store.close(); // from now on every write to the database fails
    await expectLater(CalendarOutbox.instance.retryFailed(id), throwsA(anything));
    expect(ProblemCenter.instance.active.any((p) => p.id == id), isTrue,
        reason: 'still listed, so she can try again');
  });

  test('an account change during a send stops it: nothing goes to the new account',
      () async {
    final c = open();
    server.offline = true;
    for (final t in ['A', 'B']) {
      await c.createEvent(
          title: t, start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
    }
    server.offline = false;
    server.duringCreate = () async {
      account = 'other@x';
      await c.listEvents(mon, sun); // notices the new account
    };
    await c.flush();
    expect(server.log, ['create A']);
    expect(CalendarOutbox.instance.queued.value, 0);
    final old = ProblemCenter.instance.active
        .firstWhere((p) => p.id == 'calendar:old-account:google');
    expect(old.message, contains('1 calendar change'));
    await c.flush();
    expect(server.log, ['create A']);
  });

  test('a refused change from the previous account is not offered to the new one',
      () async {
    final c = open();
    await c.createEvent(
        title: 'Shared', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    final shared = (await c.listEvents(mon, sun)).single;
    server.refuse = shared.id;
    server.offline = true;
    await c.updateEvent(shared, title: 'Shared 2');
    server.offline = false;
    await c.flush();
    final id = ProblemCenter.instance.active
        .firstWhere((p) => p.id.startsWith('calendar:failed:'))
        .id;
    c.dispose();
    account = 'other@x';
    final again = open();
    await again.listEvents(mon, sun);
    expect(await again.retryFailed(id), isFalse);
    expect(ProblemCenter.instance.active.any((p) => p.id == 'calendar:old-account:google'),
        isTrue);
  });

  group('a read that goes wrong never hides events', () {
    test('an event made online stays when the next read fails, and it is said', () async {
      final c = open();
      await c.createEvent(
          title: 'Early', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      expect(await titles(c), ['Early']);

      server.readTrouble = true;
      await c.createEvent(
          title: 'Made here', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
      expect(server.log, contains('create Made here'), reason: 'sent, not queued');
      expect(await titles(c), ['Early', 'Made here']);
      expect(c.warning, isNotNull, reason: 'the calendar must not just stop updating');

      // Once reads work again the server's answer is the truth, without doubles.
      server.readTrouble = false;
      expect(await titles(c), ['Early', 'Made here']);
      expect(c.warning, isNull);
    });

    test('changed and deleted online, then a failed read: shown as changed', () async {
      final c = open();
      await c.createEvent(
          title: 'Move me', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      await c.createEvent(
          title: 'Drop me', start: DateTime(2026, 11, 26, 9), end: DateTime(2026, 11, 26, 10));
      final shown = await c.listEvents(mon, sun);
      await c.updateEvent(shown.firstWhere((e) => e.title == 'Move me'),
          title: 'Moved', start: DateTime(2026, 11, 27, 9), end: DateTime(2026, 11, 27, 10));
      await c.deleteEvent(shown.firstWhere((e) => e.title == 'Drop me'));

      server.readTrouble = true;
      expect(await titles(c), ['Moved']);
    });

    test('one calendar failing keeps its saved events and refreshes the others', () async {
      final c = open();
      server.events['h'] = CalendarEvent(
          id: 'h', calendarId: 'g:ro', title: 'Holiday',
          start: DateTime(2026, 11, 26), end: DateTime(2026, 11, 27), isAllDay: true);
      await c.createEvent(
          title: 'Mine', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      expect(await titles(c), ['Holiday', 'Mine']);

      server.failing = {'g:ro'};
      await c.createEvent(
          title: 'New', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
      expect(await titles(c), ['Holiday', 'Mine', 'New']);
      expect(c.warning, 'Could not read Holidays');

      // And it stays that way in the saved copy.
      server.offline = true;
      expect(await titles(c), ['Holiday', 'Mine', 'New']);
      expect(c.warning, isNull, reason: 'no connection is not an error');
    });
  
    test('deleted on another device, then one calendar fails: it stays deleted', () async {
      final c = open();
      await c.createEvent(
          title: 'Made', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      server.events.clear(); // deleted on the phone
      server.failing = {'g:ro'}; // another calendar can't be read
      expect(await titles(c), isEmpty, reason: 'its calendar answered: no ghost');
    });

    test("a read of another week doesn't drop what this week still needs", () async {
      final c = open();
      final nextMon = DateTime(2026, 11, 30), nextSun = DateTime(2026, 12, 7);
      Future<List<String>> next() async =>
          (await c.listEvents(nextMon, nextSun)).map((e) => e.title).toList();
      expect(await next(), isEmpty);
      await c.createEvent(
          title: 'Next week', start: DateTime(2026, 12, 1, 9), end: DateTime(2026, 12, 1, 10));
      server.readTrouble = true;
      expect(await next(), ['Next week']);
      server.readTrouble = false;
      expect(await titles(c), isEmpty); // this week read fine
      server.readTrouble = true;
      expect(await next(), ['Next week'], reason: 'still not in the saved copy');
    });
  });

  group('the previous account\'s refused changes', () {
    OfflineCalendar? current;

    Future<void> restart() async {
      current?.dispose();
      ProblemCenter.instance.reset();
      CalendarOutbox.instance.queued.value = 0;
      CalendarOutbox.instance.takeFailures();
      current = open();
      await current!.listEvents(mon, sun);
    }

    /// A new event made under me@x that the server refuses: it ends up in the
    /// failed table. Then the app restarts with [account] = other@x.
    Future<void> refusedThenOtherAccount(List<String> titles, {bool alsoWaiting = false}) async {
      final c = open();
      server.offline = true;
      for (final t in titles) {
        server.refuseTitles.add(t);
        await c.createEvent(
            title: t, start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      }
      server.offline = false;
      await c.flush();
      expect(await store.loadFailed('google'), hasLength(titles.length));
      if (alsoWaiting) {
        server.offline = true;
        await c.createEvent(
            title: 'Waiting', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
        expect(await store.loadOutbox('google'), hasLength(1));
        server.offline = false;
      }
      c.dispose();
      account = 'other@x';
      await restart();
    }

    Problem? oldAccountProblem() => ProblemCenter.instance.active
        .where((p) => p.id == 'calendar:old-account:google')
        .firstOrNull;

    void expectNothingLeft() {
      expect(oldAccountProblem(), isNull);
      expect(ProblemCenter.instance.active.where((p) => p.id.startsWith('calendar:failed:')),
          isEmpty);
    }

    test('are offered as old-account changes, not as failed ones', () async {
      await refusedThenOtherAccount(['Refused']);
      expect(oldAccountProblem()!.message, contains('1 calendar change'));
      expect(ProblemCenter.instance.active.where((p) => p.id.startsWith('calendar:failed:')),
          isEmpty);
    });

    test('sent to the new account: gone after a restart and not sent again', () async {
      await refusedThenOtherAccount(['Refused']);
      server.refuseTitles.clear();
      await current!.sendOldAccountChanges();
      expect(server.events.values.map((e) => e.title), ['Refused']);
      expect(await store.loadFailed('google'), isEmpty);
      expect(await store.loadOutbox('google'), isEmpty);

      await restart();
      expectNothingLeft();
      expect(await store.loadFailed('google'), isEmpty);
      await current!.flush();
      await current!.listEvents(mon, sun);
      expect(server.events.values.map((e) => e.title), ['Refused'], reason: 'no duplicate');
      expect(server.log, ['create Refused']);
      expectNothingLeft();
    });

    test('discarded: gone after a restart, nothing sent', () async {
      await refusedThenOtherAccount(['Refused']);
      await current!.discardOldAccountChanges();
      expect(await store.loadFailed('google'), isEmpty);

      await restart();
      expectNothingLeft();
      expect(await store.loadFailed('google'), isEmpty);
      expect(server.events, isEmpty);
    });

    test('one waiting and one refused: both sent, each cleared from its own table', () async {
      await refusedThenOtherAccount(['Refused'], alsoWaiting: true);
      expect(oldAccountProblem()!.message, contains('2 calendar changes'));
      server.refuseTitles.clear();
      await current!.sendOldAccountChanges();
      expect(server.events.values.map((e) => e.title).toList()..sort(), ['Refused', 'Waiting']);
      expect(await store.loadFailed('google'), isEmpty);
      expect(await store.loadOutbox('google'), isEmpty);

      await restart();
      expectNothingLeft();
      await current!.flush();
      expect(server.events, hasLength(2), reason: 'no duplicates');
    });

    test('one waiting and one refused: both discarded from their own tables', () async {
      await refusedThenOtherAccount(['Refused'], alsoWaiting: true);
      await current!.discardOldAccountChanges();
      expect(await store.loadFailed('google'), isEmpty);
      expect(await store.loadOutbox('google'), isEmpty);

      await restart();
      expectNothingLeft();
      expect(server.events, isEmpty);
    });
  });

  group('event details', () {
    final dentist = CalendarEvent(
        id: 'e1',
        calendarId: 'g:me@x',
        title: 'Dentist',
        start: DateTime(2026, 11, 24, 9),
        end: DateTime(2026, 11, 24, 10));

    test('offline: the error comes through, not the bare list event', () async {
      final c = open();
      server.events['e1'] = dentist;
      server.offline = true;
      await expectLater(
          c.loadDetails(dentist),
          throwsA(isA<CalendarException>().having((e) => e.offline, 'offline', isTrue)));
    });

    test('a waiting new event and a refused one answer locally, without the server', () async {
      final c = open();
      server.offline = true;
      await c.createEvent(
          title: 'Waiting', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
      final waiting = (await c.listEvents(mon, sun)).single;
      expect(OfflineCalendar.isPendingId(waiting.id), isTrue);
      // The server would throw if asked (offline); answering means it wasn't.
      expect((await c.loadDetails(waiting)).title, 'Waiting');

      server.refuseTitles.add('Waiting');
      server.offline = false;
      await c.flush();
      final notSaved = (await c.listEvents(mon, sun)).single;
      expect(OfflineCalendar.isNotSavedId(notSaved.id), isTrue);
      server.offline = true;
      expect((await c.loadDetails(notSaved)).id, notSaved.id);
      expect(server.log, isEmpty);
    });
  });
}
