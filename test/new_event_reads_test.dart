// Every way an event she just made (or changed, or deleted) on the Mac could
// fail to show, or show and then vanish, as deterministic tests of the real
// CompositeCalendarProvider -> OfflineCalendar -> GoogleCalendarProvider stack
// and the real database against test/support/fake_google.dart. The numbers are
// those of the scenario list; the randomised version is calendar_fuzz_test.dart.
//
// (A test marked `skip: 'BUG: ...'` would be a real bug in the app; the 1.0.4
// ones are fixed.)
import 'dart:async';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_google.dart';

class _NoDevice implements CalendarProvider {
  @override
  bool get isAvailable => false;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

/// The app as on her Mac, signed in to Google, with a working past: the
/// calendar list is known and saved.
class Rig {
  Rig({this.requestTimeout = const Duration(seconds: 5)});

  final Duration requestTimeout;
  final google = FakeGoogle();
  late PlannerStore store;
  late CalendarAccounts accounts;
  late CompositeCalendarProvider app;

  // Week 0 is the week of Monday 30 Nov 2026; week 1 the next one.
  final w0 = DateTime(2026, 11, 30), w1 = DateTime(2026, 12, 7), w2 = DateTime(2026, 12, 14);
  DateTime at(int week, int day, int hour, [int minute = 0]) => DateTime(
      2026, 11, 30 + 7 * week + day, hour, minute);

  Future<void> open() async {
    SharedPreferences.setMockInitialValues({'google_refresh': 'rt', 'google_email': 'me@x.com'});
    store = await PlannerStore.open(path: inMemoryDatabasePath);
    CalendarOutbox.instance.attach(store);
    CalendarOutbox.instance.queued.value = 0;
    CalendarOutbox.instance.takeFailures();
    OfflineCalendar.isHidden = (_) => false;
    ProblemCenter.instance.reset();
    await launch();
    await app.listCalendars();
  }

  Future<void> launch() async {
    accounts = CalendarAccounts(
      firstDav: CalDavProvider(client: MockClient((r) async => http.Response('', 500))),
      firstGoogle: GoogleCalendarProvider(
          clientId: 'id', clientSecret: 's', client: google.client, requestTimeout: requestTimeout),
    );
    await accounts.load();
    app = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
  }

  void stop() {
    for (final a in accounts.slots) {
      a.provider.dispose();
    }
  }

  /// Closes and opens the app again (same database and sign-in).
  Future<void> restart() async {
    stop();
    CalendarOutbox.instance.queued.value = 0;
    await launch();
  }

  Future<void> close() async {
    stop();
    // Let a copy still being saved finish.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await store.close();
  }

  /// Week [w] as the screen reads it.
  Future<({List<CalendarEvent> events, String? problem})> read([int w = 0]) =>
      app.readEvents(at(w, 0, 0), at(w + 1, 0, 0));

  Future<List<String>> titles([int w = 0]) async =>
      names((await read(w)).events);

  static List<String> names(List<CalendarEvent> l) => [for (final e in l) e.title]..sort();

  /// Makes an event as the Mac's "new event" box does.
  Future<String> create(String title, DateTime start,
          {Duration length = const Duration(hours: 1), EventExtras extras = const EventExtras()}) =>
      app.createEvent(title: title, start: start, end: start.add(length), extras: extras);

  /// The events on the screen, then (reads failing) the saved copy and
  /// what was sent, as the next read shows.
  Future<List<String>> whileGoogleFails([int w = 0]) async {
    google.inject(Fault.http500, on: Target.reads);
    final t = await titles(w);
    google.clearFaults();
    return t;
  }

  OfflineCalendar get offline => accounts.slots.last.provider;
}

void main() {
  late Rig r;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    r = Rig();
    await r.open();
  });
  tearDown(() => r.close());

  // --- 2: the answer to a create is lost after Google stored it -----------------

  test('2: the answer to a create is lost: it is made once, not twice', () async {
    r.google.inject(Fault.lostAnswer, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10));
    final shown = await r.titles();
    expect(r.google.byTitle('Dentist'), hasLength(1), reason: 'Google got it twice');
    expect(shown, ['Dentist']);
  });

  test('2c: a delete whose answer is lost is not reported as a failure', () async {
    await r.create('Old', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    r.google.inject(Fault.lostAnswer, on: Target.writes, times: 1);
    await r.app.deleteEvent(e);
    await r.titles(); // the queued delete is sent again: Google says it is gone (410)
    expect(r.google.byTitle('Old'), isEmpty);
    expect(CalendarOutbox.instance.takeFailures(), isEmpty,
        reason: 'she is told "Could not send" for something that worked');
  });

  test('2d: an edit whose answer is lost is simply applied again', () async {
    await r.create('Old', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    r.google.inject(Fault.lostAnswer, on: Target.writes, times: 1);
    await r.app.updateEvent(e, title: 'New');
    expect(await r.titles(), ['New']);
    expect(CalendarOutbox.instance.takeFailures(), isEmpty);
  });

  test('2e: a change waiting in the queue meets Google\'s rate limit (403): it is kept for later', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10)); // queued
    r.google.inject(Fault.http403, on: Target.writes, times: 1); // "Rate Limit Exceeded"
    await r.titles(); // the read sends it, and is refused
    expect(await r.titles(), ['Dentist']);
    expect(r.google.byTitle('Dentist'), hasLength(1), reason: 'the event was thrown away');
  });

  // --- 3: the local database fails -----------------------------------------------

  test('3: the database fails after a create that worked: it still shows', () async {
    await r.titles();
    await r.store.close(); // disk full / locked from now on
    await r.create('Dentist', r.at(0, 1, 10));
    expect(r.google.byTitle('Dentist'), hasLength(1));
    final res = await r.read();
    expect(Rig.names(res.events), ['Dentist'], reason: 'problem: ${res.problem}');
  });

  test('3b: the database fails and Google cannot be read: what was sent shows', () async {
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    await r.store.close();
    expect(await r.whileGoogleFails(), ['Dentist']);
  });

  test('3c: an offline create while the database fails is reported, not silent', () async {
    await r.titles();
    await r.store.close();
    r.google.inject(Fault.offline, on: Target.writes);
    Object? error;
    try {
      await r.create('Dentist', r.at(0, 1, 10));
    } catch (e) {
      error = e;
    }
    // She must be told (the caller gets an error), or it must be kept.
    expect(error != null || CalendarOutbox.instance.queued.value > 0, isTrue);
  });

  // --- 11: Google is slow to catch up ---------------------------------------------

  test('11: a read right after a create, answered from before it, still shows it', () async {
    await r.titles();
    r.google.lagRequests = 3;
    await r.create('Dentist', r.at(0, 1, 10));
    expect(await r.titles(), ['Dentist'], reason: 'the first read is out of date');
    expect(r.google.staleServed, greaterThan(0));
  });

  test('11b: ...an event moved on the Mac stays moved', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    r.google.lagRequests = 3;
    await r.app.updateEvent(e, start: r.at(0, 3, 15), end: r.at(0, 3, 16));
    final shown = (await r.read()).events.single;
    expect(shown.start, r.at(0, 3, 15), reason: 'shown at its old time again');
  });

  test('11c: ...an event deleted on the Mac stays deleted', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    r.google.lagRequests = 3;
    await r.app.deleteEvent(e);
    expect(await r.titles(), isEmpty, reason: 'the deleted event came back');
  });

  test('11d: the read after the lag has passed is right', () async {
    await r.titles();
    r.google.lagRequests = 3;
    await r.create('Dentist', r.at(0, 1, 10));
    await r.titles();
    r.google.endLag();
    expect(await r.titles(), ['Dentist']);
  });

  // --- 12: iCloud (CalDAV) lags too: the same wrapper, so the same code -------------

  test('12: a lagging CalDAV-style server: the same OfflineCalendar logic', () async {
    final server = _SlowServer();
    final c = OfflineCalendar(server,
        source: 'caldav', idPrefix: 'caldav:', account: () => 'her|x', retryEvery: const Duration(hours: 1));
    addTearDown(c.dispose);
    final from = r.at(0, 0, 0), to = r.at(1, 0, 0);
    await c.listEvents(from, to);
    server.lag = 1;
    await c.createEvent(title: 'Dentist', start: r.at(0, 1, 10), end: r.at(0, 1, 11));
    expect((await c.listEvents(from, to)).map((e) => e.title), ['Dentist']);
  });

  // --- 13: reads that overlap, an older answer arriving last -----------------------------

  test('13: a read that started before the create returns after another read', () async {
    await r.titles();
    final release = r.google.holdNextEventReads(3); // one slow read, 3 calendars
    final slow = r.read(); // asked before she creates; its answer is slow
    await pumpEventQueue();
    await r.create('Dentist', r.at(0, 1, 10));
    expect(await r.titles(), ['Dentist'], reason: 'the later read has it');
    release();
    expect(Rig.names((await slow).events), ['Dentist'],
        reason: 'the slow read, laid over with what was sent, still has it');
    expect(await r.titles(), ['Dentist'], reason: 'and the next read');
  });

  test('13b: ...and the older answer does not overwrite the saved copy', () async {
    await r.titles();
    final release = r.google.holdNextEventReads(3);
    final slow = r.read();
    await pumpEventQueue();
    await r.create('Dentist', r.at(0, 1, 10));
    expect(await r.titles(), ['Dentist']);
    release();
    await slow;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Google cannot be read: the saved copy must be the newer one.
    expect(await r.whileGoogleFails(), ['Dentist']);
  });

  test('13c: a read that times out and ends later does not hurt', () async {
    await r.close();
    r = Rig(requestTimeout: const Duration(milliseconds: 80));
    await r.open();
    await r.titles();
    r.google.inject(Fault.stallBeforeHeaders, on: Target.events, times: 3);
    final timedOut = await r.read();
    expect(timedOut.problem, isNotNull);
    await r.create('Dentist', r.at(0, 1, 10));
    expect(await r.titles(), ['Dentist']);
  });

  // --- 14: the reminders read other ranges through the same code ------------------------

  test('14: a reminders read of a longer range does not undo the new event', () async {
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    // What the app's reminders do: read today and the days after.
    await r.app.listEvents(r.at(0, 0, 0), r.at(2, 0, 0));
    expect(await r.titles(), ['Dentist']);
    expect(await r.whileGoogleFails(), ['Dentist']);
  });

  test('14b: ...with Google lagging when the reminders read', () async {
    await r.titles();
    r.google.lagRequests = 3;
    await r.create('Dentist', r.at(0, 1, 10));
    await r.app.listEvents(r.at(0, 0, 0), r.at(2, 0, 0)); // takes the stale answer
    r.google.endLag();
    expect(await r.whileGoogleFails(), ['Dentist']);
  });

  // --- 15: a repeating event ------------------------------------------------------------

  test('15: a new repeating event shows, and stays when the next read fails', () async {
    await r.titles();
    await r.create('Gym', r.at(0, 1, 7), extras: const EventExtras(repeat: 'FREQ=DAILY;COUNT=3'));
    expect(await r.titles(), ['Gym', 'Gym', 'Gym'], reason: 'a good read has the three');
    await r.create('Yoga', r.at(0, 4, 7), extras: const EventExtras(repeat: 'FREQ=DAILY;COUNT=2'));
    expect(await r.whileGoogleFails(), ['Gym', 'Gym', 'Gym', 'Yoga', 'Yoga'],
        reason: 'the read right after she made it failed');
  });

  test('15b: a new repeating event while Google lags', () async {
    await r.titles();
    r.google.lagRequests = 3;
    await r.create('Gym', r.at(0, 1, 7), extras: const EventExtras(repeat: 'FREQ=DAILY;COUNT=3'));
    expect(await r.titles(), ['Gym', 'Gym', 'Gym']);
  });

  // --- 16: the app is restarted between creating and the first good read -------------------

  test('16: restart, then Google cannot be read: the event she made is still there', () async {
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    expect(await r.whileGoogleFails(), ['Dentist'], reason: 'before the restart it is');
    await r.restart();
    expect(await r.whileGoogleFails(), ['Dentist']);
  });

  test('16b: restart, then a lagging read', () async {
    await r.titles();
    r.google.lagRequests = 3;
    await r.create('Dentist', r.at(0, 1, 10));
    await r.restart();
    expect(await r.titles(), ['Dentist']);
  });

  test('16c: restart, an event she deleted does not come back while reads fail', () async {
    await r.create('Old', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    await r.app.deleteEvent(e);
    await r.restart();
    expect(await r.whileGoogleFails(), isEmpty);
  });

  test('16d: restart with a change waiting in the queue is fine (saved in the database)', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes);
    await r.create('Dentist', r.at(0, 1, 10)); // queued
    await r.restart();
    expect(await r.titles(), ['Dentist'], reason: 'still offline: from the queue');
    r.google.clearFaults();
    expect(await r.titles(), ['Dentist']);
    expect(r.google.byTitle('Dentist'), hasLength(1));
  });

  // --- 17: the first read after creating fails ------------------------------------------

  for (final entry in {
    'a 500': () => r.google.inject(Fault.http500, on: Target.reads),
    'a 403 (rate limit)': () => r.google.inject(Fault.http403, on: Target.reads),
    'a 429': () => r.google.inject(Fault.http429, on: Target.reads),
    'the token request failing': () {
      r.google.expireTokens();
      r.google.inject(Fault.http500, on: Target.token);
    },
    'a Wi-Fi login page': () => r.google.inject(Fault.html, on: Target.reads),
    'a cut-off answer': () => r.google.inject(Fault.truncatedJson, on: Target.reads),
    'a connection that died': () => r.google.inject(Fault.reset, on: Target.reads),
  }.entries) {
    test('17: the first read after creating fails with ${entry.key}', () async {
      await r.titles();
      await r.create('Dentist', r.at(0, 1, 10));
      entry.value();
      final res = await r.read();
      expect(Rig.names(res.events), ['Dentist']);
      expect(res.problem, isNotNull, reason: 'she is told');
    });
  }

  test('17: the first read after creating stalls', () async {
    await r.close();
    r = Rig(requestTimeout: const Duration(milliseconds: 80));
    await r.open();
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    r.google.inject(Fault.stallMidBody, on: Target.events);
    final res = await r.read();
    expect(Rig.names(res.events), ['Dentist']);
    expect(res.problem, isNotNull);
  });

  test('17b: only its calendar fails, the others answer', () async {
    await r.titles();
    r.google.add('Meeting', r.at(0, 2, 9), r.at(0, 2, 10), calendar: 'work@x.com');
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10)); // goes to me@x.com
    r.google.inject(Fault.http500, on: Target.events, calendar: 'me@x.com');
    final res = await r.read();
    expect(Rig.names(res.events), ['Dentist', 'Meeting']);
    expect(res.problem, isNotNull);
  });

  test('17c: its calendar fails, another answers with a new event too', () async {
    await r.titles();
    r.google.add('Meeting', r.at(0, 2, 9), r.at(0, 2, 10), calendar: 'work@x.com');
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    r.google.add('Lunch', r.at(0, 2, 12), r.at(0, 2, 13), calendar: 'work@x.com');
    r.google.inject(Fault.http500, on: Target.events, calendar: 'me@x.com');
    expect(Rig.names((await r.read()).events), ['Dentist', 'Lunch', 'Meeting']);
  });

  // --- 18: many events, paged ------------------------------------------------------------

  test('18: the new event is on page 2 of more than 250', () async {
    for (var i = 0; i < 300; i++) {
      r.google.add('e$i', r.at(0, 0, 8), r.at(0, 0, 9));
    }
    await r.titles();
    await r.create('Late', r.at(0, 5, 20));
    final t = await r.titles();
    expect(t, hasLength(301));
    expect(t.where((x) => x == 'Late'), hasLength(1));
    expect(r.google.answers.where((a) => a.key.startsWith('GET events/me@x.com')).length,
        greaterThan(2), reason: 'it was paged');
  });

  test('18b: page 2 fails while page 1 answered', () async {
    for (var i = 0; i < 300; i++) {
      r.google.add('e$i', r.at(0, 0, 8), r.at(0, 0, 9));
    }
    await r.titles();
    await r.create('Late', r.at(0, 5, 20));
    r.google.inject(Fault.http500, on: Target.events, laterPages: true);
    final res = await r.read();
    expect(res.problem, isNotNull);
    expect(res.events.where((e) => e.title == 'Late'), hasLength(1));
    expect(res.events, hasLength(301), reason: 'the saved copy fills in the calendar that failed');
  });

  // --- 19: a queued create with a pending id, then the flush --------------------------------

  test('19: a create made offline shows once, before and after it is sent', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes);
    final id = await r.create('Dentist', r.at(0, 1, 10));
    expect(OfflineCalendar.isPendingId(id), isTrue);
    expect(await r.titles(), ['Dentist']);
    r.google.clearFaults();
    expect(await r.titles(), ['Dentist'], reason: 'sent by this read: not twice');
    expect(await r.titles(), ['Dentist']);
    expect(r.google.byTitle('Dentist'), hasLength(1));
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('19b: edited while waiting, then sent: one event with the edit', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes);
    await r.create('Dentist', r.at(0, 1, 10));
    final pending = (await r.read()).events.single;
    await r.app.updateEvent(pending, title: 'Dentist 2');
    r.google.clearFaults();
    expect(await r.titles(), ['Dentist 2']);
    expect(r.google.byTitle('Dentist 2'), hasLength(1));
    expect(r.google.byTitle('Dentist'), isEmpty);
  });

  test('19c: no calendar list was ever saved; edited by its waiting copy after it was sent', () async {
    await r.close();
    r = Rig();
    // A fresh start with no calendar list saved yet.
    SharedPreferences.setMockInitialValues({'google_refresh': 'rt', 'google_email': 'me@x.com'});
    r.store = await PlannerStore.open(path: inMemoryDatabasePath);
    CalendarOutbox.instance.attach(r.store);
    CalendarOutbox.instance.queued.value = 0;
    await r.launch();
    r.google.inject(Fault.offline, on: Target.writes);
    await r.create('Dentist', r.at(0, 1, 10));
    // The page shows the waiting copy; Google comes back and a read sends it.
    final waiting = (await r.read()).events.single;
    r.google.clearFaults();
    expect(await r.titles(), ['Dentist']);
    await r.app.updateEvent(waiting, start: r.at(0, 2, 10), end: r.at(0, 2, 11));
    final shown = await r.read();
    expect(Rig.names(shown.events), ['Dentist']);
    expect(shown.events.single.start, r.at(0, 2, 10), reason: 'the edit did not reach Google');
    expect(CalendarOutbox.instance.takeFailures(), isEmpty);
  });

  // --- 28: her phone changes the same event --------------------------------------------------

  test('28: the phone deletes an event the Mac just made', () async {
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    r.google.remove(r.google.byTitle('Dentist').single.id);
    expect(await r.titles(), isEmpty);
    expect(await r.titles(), isEmpty);
  });

  test('28b: the phone moves an event the Mac just made', () async {
    await r.titles();
    await r.create('Dentist', r.at(0, 1, 10));
    r.google.change(r.google.byTitle('Dentist').single.id, start: r.at(0, 3, 14), end: r.at(0, 3, 15));
    final e = (await r.read()).events.single;
    expect(e.start, r.at(0, 3, 14));
  });

  test('28c: the Mac moves, then the phone moves it again', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    await r.app.updateEvent(e, start: r.at(0, 2, 10), end: r.at(0, 2, 11));
    r.google.change(e.id, start: r.at(0, 4, 8), end: r.at(0, 4, 9));
    final shown = (await r.read()).events;
    expect(shown, hasLength(1));
    expect(shown.single.start, r.at(0, 4, 8));
  });

  test('28d: the Mac moves an event to the next week, the phone then deletes it', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    await r.app.updateEvent(e, start: r.at(1, 1, 10), end: r.at(1, 1, 11));
    expect(await r.titles(1), ['Dentist']);
    r.google.remove(e.id);
    expect(await r.titles(1), isEmpty, reason: 'a ghost of the event stays');
  });

  test('28e: moved to the next week by the Mac, then moved again: shown twice', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final e = (await r.read()).events.single;
    await r.app.updateEvent(e, start: r.at(1, 1, 10), end: r.at(1, 1, 11));
    final moved = (await r.read(1)).events.single;
    await r.app.updateEvent(moved, start: r.at(1, 2, 10), end: r.at(1, 2, 11));
    expect((await r.read(1)).events, hasLength(1), reason: 'once at the new time and once at the old');
  });

  test('28f: the phone moved it, the Mac deletes its out-of-date copy while reads fail', () async {
    await r.create('Dentist', r.at(0, 1, 10));
    final stale = (await r.read()).events.single;
    r.google.change(stale.id, start: r.at(0, 3, 14), end: r.at(0, 3, 15));
    await r.titles(); // the page is reloaded elsewhere; the old copy is still in her hand
    await r.app.deleteEvent(stale);
    expect(await r.whileGoogleFails(), isEmpty, reason: 'the deleted event came back');
  });

  // --- A9: a send that hangs must not hold up reading -------------------------------------

  test('A9: a create that hangs does not hold up the reads: saved events within the timeout', () async {
    await r.close();
    r = Rig(requestTimeout: const Duration(seconds: 30));
    await r.open();
    final saved = CompositeCalendarProvider.accountTimeout;
    CompositeCalendarProvider.accountTimeout = const Duration(milliseconds: 400);
    addTearDown(() => CompositeCalendarProvider.accountTimeout = saved);
    await r.create('Old', r.at(0, 2, 9));
    expect(await r.titles(), ['Old']);

    r.google.inject(Fault.stallBeforeHeaders, on: Target.writes, times: 1);
    unawaited(r.create('Hung', r.at(0, 3, 9)).then<void>((_) {}, onError: (Object _) {}));
    await pumpEventQueue();
    // Google does not answer the reads either (the Mac just woke up).
    r.google.inject(Fault.stallBeforeHeaders, on: Target.events, times: 3);
    final watch = Stopwatch()..start();
    final res = await r.read();
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)),
        reason: 'the fallback to the saved copy waited for the stuck send');
    expect(Rig.names(res.events), ['Old']);
    expect(res.problem, isNotNull);
    // And the saved copy by itself, at once.
    watch.reset();
    expect(Rig.names(await r.app.savedEvents(r.at(0, 0, 0), r.at(1, 0, 0))), ['Old']);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  // --- A6: the device chooses the id of a new event ----------------------------------------

  test('A6: every create carries an id of its own, and the same one when sent again', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10)); // queued
    final queued = (await r.store.loadOutbox('google')).single.$2;
    final idInQueue = RegExp(r'"id":"([a-v0-9]{20,})"').firstMatch(queued)?.group(1);
    expect(idInQueue, isNotNull, reason: 'stored with the waiting change: $queued');
    await r.titles(); // sent
    expect(r.google.byTitle('Dentist').single.id, idInQueue);
    await r.create('Lunch', r.at(0, 2, 12));
    expect(r.google.byTitle('Lunch').single.id, matches(RegExp(r'^[a-v0-9]{20,}$')));
  });

  // --- A7: a refused change is never thrown away ---------------------------------------------

  Future<String> refusedCreate() async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10)); // queued
    // Her calendar became read-only meanwhile.
    r.google.calendars.first.role = 'reader';
    await r.titles(); // sent, refused
    return ProblemCenter.instance.active
        .firstWhere((p) => p.id.startsWith('calendar:failed:google:'))
        .id;
  }

  test('A7: refused when sent later: kept, shown as not saved, reported, and survives a restart', () async {
    final id = await refusedCreate();
    expect(r.google.byTitle('Dentist'), isEmpty);
    expect(CalendarOutbox.instance.queued.value, 0);
    var shown = (await r.read()).events;
    expect(Rig.names(shown), ['Dentist'], reason: 'still on her page');
    expect(OfflineCalendar.isNotSavedId(shown.single.id), isTrue);
    expect((await r.store.loadFailed('google')), hasLength(1));
    expect(ProblemCenter.instance.active.where((p) => p.id == id), hasLength(1));
    await r.restart();
    ProblemCenter.instance.reset();
    shown = (await r.read()).events;
    expect(Rig.names(shown), ['Dentist']);
    expect(ProblemCenter.instance.active.map((p) => p.id), contains(id),
        reason: 'reported again after the restart');
  });

  test('A7: Try again sends it once the calendar works', () async {
    final id = await refusedCreate();
    r.google.calendars.first.role = 'owner';
    await CalendarOutbox.instance.retryFailed(id);
    expect(r.google.byTitle('Dentist'), hasLength(1));
    expect(await r.titles(), ['Dentist']);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(await r.store.loadFailed('google'), isEmpty);
  });

  test('A7: save to another calendar', () async {
    final id = await refusedCreate();
    await CalendarOutbox.instance.moveFailed(id, 'google:work@x.com');
    expect(r.google.byTitle('Dentist').single.calendar, 'work@x.com');
    expect(await r.titles(), ['Dentist']);
    expect(ProblemCenter.instance.active, isEmpty);
  });

  test('A7: discard removes it for good', () async {
    final id = await refusedCreate();
    await CalendarOutbox.instance.discardFailed(id);
    expect(await r.titles(), isEmpty);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(await r.store.loadFailed('google'), isEmpty);
  });

  test('A7: deleting or editing the not-saved copy changes the kept entry', () async {
    await refusedCreate();
    final shown = (await r.read()).events.single;
    await r.app.updateEvent(shown, title: 'Dentist 2');
    expect(await r.titles(), ['Dentist 2']);
    await r.app.deleteEvent((await r.read()).events.single);
    expect(await r.titles(), isEmpty);
    expect(ProblemCenter.instance.active, isEmpty);
  });

  // --- A8: another account does not delete what is waiting -------------------------------------

  Future<void> otherAccount() async {
    r.stop();
    SharedPreferences.setMockInitialValues({
      'google_refresh': 'rt',
      'google_email': 'new@x.com',
      'calendar_cache_account_google': 'me@x.com',
    });
    CalendarOutbox.instance.queued.value = 0;
    await r.launch();
  }

  test('A8: a different account: waiting changes are kept and reported, not sent or deleted', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10)); // queued, as me@x.com
    await otherAccount();
    expect(await r.titles(), isEmpty, reason: 'not shown or sent under the new account');
    expect(r.google.byTitle('Dentist'), isEmpty);
    expect(await r.store.loadOutbox('google'), hasLength(1), reason: 'kept');
    final p = ProblemCenter.instance.active.singleWhere((p) => p.id == 'calendar:old-account:google');
    expect(p.message, contains('1'));
    expect(p.actionLabel, isNotNull);
  });

  test('A8: ...sent to the new account when she says so', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10));
    await otherAccount();
    await r.titles();
    await CalendarOutbox.instance.sendOldAccountChanges('google');
    expect(r.google.byTitle('Dentist'), hasLength(1));
    expect(await r.titles(), ['Dentist']);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(await r.store.loadOutbox('google'), isEmpty);
  });

  test('A8: ...or discarded', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10));
    await otherAccount();
    await r.titles();
    await CalendarOutbox.instance.discardOldAccountChanges('google');
    expect(await r.titles(), isEmpty);
    expect(r.google.byTitle('Dentist'), isEmpty);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(await r.store.loadOutbox('google'), isEmpty);
  });

  test('A8: discarding from the problem asks once more', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes, times: 1);
    await r.create('Dentist', r.at(0, 1, 10));
    await otherAccount();
    await r.titles();
    Problem p() => ProblemCenter.instance.active.singleWhere((p) => p.id == 'calendar:old-account:google');
    await p().extraActions.singleWhere((a) => a.label == 'Discard them').run();
    expect(await r.store.loadOutbox('google'), hasLength(1), reason: 'not yet: it asks first');
    expect(p().message, contains('Really discard'));
    await p().action!(); // Keep them
    expect(p().message, isNot(contains('Really')));
    await p().extraActions.singleWhere((a) => a.label == 'Discard them').run();
    await p().extraActions.singleWhere((a) => a.label == 'Yes, discard them').run();
    expect(await r.store.loadOutbox('google'), isEmpty);
    expect(ProblemCenter.instance.active, isEmpty);
  });

  // --- E5: a waiting event does not move when the time zone changes -----------------------------

  test('E5: waiting timed events are stored as instants, old rows are still read', () async {
    await r.titles();
    r.google.inject(Fault.offline, on: Target.writes);
    await r.create('Dentist', r.at(0, 1, 10));
    final row = (await r.store.loadOutbox('google')).single.$2;
    expect(row, contains(r.at(0, 1, 10).toUtc().toIso8601String()));
    // A row written by an older version: local time without an offset.
    await r.store.addToOutbox('google',
        '{"k":"create","ev":{"id":"pending:google:old","cal":"google:me@x.com","t":"Old row",'
        '"s":"${r.at(0, 2, 9).toIso8601String()}","e":"${r.at(0, 2, 10).toIso8601String()}"}}');
    await r.restart();
    final shown = (await r.read()).events;
    expect(Rig.names(shown), ['Dentist', 'Old row']);
    expect(shown.firstWhere((e) => e.title == 'Dentist').start, r.at(0, 1, 10));
    expect(shown.firstWhere((e) => e.title == 'Old row').start, r.at(0, 2, 9));
  });

  // --- I6: every failing account is reported --------------------------------------------------

  test('I6: two accounts fail for different reasons: both are in the problem', () async {
    final both = CompositeCalendarProvider(device: _Broken(), accounts: r.accounts);
    r.google.inject(Fault.http500, on: Target.reads);
    final res = await both.readEvents(r.at(0, 0, 0), r.at(1, 0, 0));
    expect(res.problem, contains('device broke'));
    expect(res.problem, contains('Google'));
  });

  // --- The status line: offline, and back ------------------------------------------------------

  test('a read without any connection marks offline, a good read marks online', () async {
    ConnectionStatus.instance.reset();
    await r.titles();
    expect(ConnectionStatus.instance.offline, isFalse);
    expect(ConnectionStatus.instance.lastOk, isNotNull);
    r.google.inject(Fault.offline, on: Target.reads);
    await r.read();
    expect(ConnectionStatus.instance.offline, isTrue);
    r.google.clearFaults();
    await r.read();
    expect(ConnectionStatus.instance.offline, isFalse);
    // Google busy is a problem to report, not "offline".
    r.google.inject(Fault.http500, on: Target.reads);
    await r.read();
    expect(ConnectionStatus.instance.offline, isFalse);
  });

  // --- A7: the buttons on a refused change ----------------------------------------------------

  test('A7: the entry has Try again, Save to another calendar, and a Discard that asks once more', () async {
    final id = await refusedCreate();
    await r.app.listCalendars(); // the account's calendars are known
    final p = ProblemCenter.instance.active.firstWhere((p) => p.id == id);
    expect(p.actionLabel, 'Try again');
    expect(p.extraActions.map((a) => a.label), ['Save to another calendar', 'Discard this event']);
    await p.extraActions.last.run();
    final asked = ProblemCenter.instance.active.firstWhere((p) => p.id == id);
    expect(asked.message, contains('Really discard'));
    expect(asked.actionLabel, 'Keep it');
    expect(await r.store.loadFailed('google'), hasLength(1), reason: 'nothing is lost yet');
    await asked.action!();
    expect(ProblemCenter.instance.active.firstWhere((p) => p.id == id).actionLabel, 'Try again');
    // Save to another calendar: filed in Work, where she may add events.
    await ProblemCenter.instance.active.firstWhere((p) => p.id == id).extraActions.first.run();
    expect(r.google.byTitle('Dentist').single.calendar, 'work@x.com');
    expect(await r.store.loadFailed('google'), isEmpty);
  });

  // --- CalDAV: the server lists the new event under its own address -----------------------------

  test('CalDAV: the event read back under another link form is not shown twice', () async {
    final server = _DavServer();
    final c = OfflineCalendar(server,
        source: 'caldav', idPrefix: 'caldav:', account: () => 'her|x', retryEvery: const Duration(hours: 1));
    addTearDown(c.dispose);
    final from = r.at(0, 0, 0), to = r.at(1, 0, 0);
    await c.listEvents(from, to);
    server.lag = 1;
    await c.createEvent(title: 'Dentist', start: r.at(0, 1, 10), end: r.at(0, 1, 11));
    expect((await c.listEvents(from, to)).map((e) => e.title), ['Dentist'], reason: 'lagging read');
    expect((await c.listEvents(from, to)).map((e) => e.title), ['Dentist'], reason: 'listed under its own link');
    expect((await c.listEvents(from, to)).map((e) => e.title), ['Dentist']);
    // And a lagging read after a delete.
    final e = (await c.listEvents(from, to)).single;
    server.lag = 1;
    await c.deleteEvent(e);
    expect(await c.listEvents(from, to), isEmpty);
  });
}

/// A server that can answer from before the last change (CalDAV-style).
class _SlowServer implements CalendarProvider {
  final events = <String, CalendarEvent>{};
  List<CalendarEvent>? _old;
  int lag = 0;
  var _n = 0;

  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => false;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;
  @override
  Future<List<CalendarInfo>> listCalendars() async =>
      const [CalendarInfo(id: 'caldav:home', name: 'Home')];

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    final src = lag > 0 && _old != null ? _old! : events.values.toList();
    if (lag > 0) lag--;
    return [for (final e in src) if (e.start.isBefore(end) && e.end.isAfter(start)) e];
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
    _old = events.values.toList();
    final id = 'u${++_n}';
    events[id] = CalendarEvent(
        id: id, calendarId: 'caldav:home', title: title, start: start, end: end);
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
    _old = events.values.toList();
    events[event.id] = event.copyWith(title: title, start: start, end: end);
  }

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async => event;
  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    _old = events.values.toList();
    events.remove(event.id);
  }
}

/// A device calendar that cannot be read.
class _Broken implements CalendarProvider {
  @override
  bool get isAvailable => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      throw const CalendarException('device broke');
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

/// A CalDAV-like server: the create answers with one link form, the list
/// shows the event under another (full address).
class _DavServer extends _SlowServer {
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
    _old = events.values.toList();
    final id = 'caldav:/cal/${extras.newId}.ics';
    events[id] = CalendarEvent(
        id: id, calendarId: 'caldav:home', title: title, start: start, end: end);
    return id;
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async => [
        for (final e in await super.listEvents(start, end))
          e.copyWith(id: e.id.replaceFirst('caldav:/cal/', 'caldav:https://h/cal/')),
      ];

  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    _old = events.values.toList();
    events.remove(event.id.replaceFirst('caldav:https://h/cal/', 'caldav:/cal/'));
  }
}
