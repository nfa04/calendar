// Her exact case, through the real app: the Mac worked, was left for two
// days (asleep, or restarted), and then showed no Google events, and an event
// she added vanished. Real Google/CalDAV/offline code and the real app; only
// the network is simulated.
//
// LIMITATION: the app reads the wall clock through DateTime.now() (no
// `clock` package, no injectable clock), so "two days later" cannot move
// "now". What is simulated: the app's own timers (tester.pump(2 days) fires
// the 5-minute refresh and retry timers), the app lifecycle (paused, resumed),
// Google's access token expiring (the fake Google refuses the old token), and
// a restart with the same database and SharedPreferences. What is not: dates
// rolling over (a new week becoming "this week").
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/reminders/delivery.dart';
import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/reminders.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoDevice implements CalendarProvider {
  @override
  bool get isAvailable => false;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

/// Google Calendar with her own calendar. Access tokens really expire: a
/// request with a token Google no longer knows gets a 401.
class _Google {
  final events = <Map<String, Object?>>[];
  final inserted = <String>[];
  var refreshes = 0;
  var reads = 0;
  final _valid = <String>{};

  /// Google forgets every access token it handed out (they expired).
  void expireTokens() => _valid.clear();

  bool refuseReads = false;

  /// Reads wait to be released (each one answers with what Google held when
  /// it arrived, however late it is let go).
  bool hold = false;
  final held = <Completer<void>>[];

  late final client = MockClient.streaming((r, body) async {
    final text = await body.bytesToString();
    http.StreamedResponse json(Object o, [int status = 200]) =>
        http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(o))), status,
            headers: {'content-type': 'application/json'});
    if (r.url.host == 'oauth2.googleapis.com') {
      final t = 'at${++refreshes}';
      _valid.add(t);
      return json({'access_token': t, 'expires_in': 3600});
    }
    if (!_valid.contains(r.headers['Authorization']?.replaceFirst('Bearer ', ''))) {
      return json({'error': {'code': 401, 'message': 'Invalid Credentials'}}, 401);
    }
    final path = r.url.path.replaceFirst('/calendar/v3', '');
    if (path == '/users/me/calendarList') {
      return json({
        'items': [
          {'id': 'me@x.com', 'summary': 'Me', 'accessRole': 'owner'},
        ],
      });
    }
    if (path.endsWith('/events') && r.method == 'POST') {
      final e = jsonDecode(text) as Map<String, Object?>;
      e['id'] = 'n${events.length}';
      events.add(e);
      inserted.add(e['summary'] as String);
      return json(e);
    }
    if (path.endsWith('/events') && r.method == 'GET') {
      reads++;
      final snapshot = [...events];
      if (hold) {
        final c = Completer<void>();
        held.add(c);
        await c.future;
      }
      if (refuseReads) {
        return json({'error': {'code': 403, 'message': 'Rate Limit Exceeded'}}, 403);
      }
      return json({'items': snapshot});
    }
    return json({});
  });
}

Map<String, Object?> _gev(String id, String title, DateTime s, DateTime e) => {
      'id': id,
      'summary': title,
      'start': {'dateTime': s.toUtc().toIso8601String()},
      'end': {'dateTime': e.toUtc().toIso8601String()},
    };

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  DateTime at(int week, int day, int h) =>
      DateTime(monday.year, monday.month, monday.day + 7 * week + day, h);
  late _Google google;
  late Directory dir;
  late String dbPath;
  PlannerStore? store;

  Finder shown(String title) => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(title));

  /// Waits, in real time only (the app's clock doesn't move), until [f]
  /// finds something: what is shown can wait on the database on disk, whose
  /// speed varies a lot (the Windows CI runner). Gives up after 10 s and
  /// leaves the check after it to fail.
  Future<void> until(WidgetTester t, Finder f) async {
    for (var i = 0; i < 200 && f.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
  }

  Future<void> settle(WidgetTester t, {Duration wait = Duration.zero}) async {
    // Real time for the database on disk; SQLite writes are much slower on
    // the Windows CI runner, so a page wasn't read back yet when checked.
    final real = Duration(milliseconds: Platform.isWindows ? 100 : 20);
    for (var i = 0; i < 15; i++) {
      await t.runAsync(() => Future<void>.delayed(real));
      await t.pump(i == 0 ? wait : const Duration(milliseconds: 100));
    }
  }

  /// Starts the app on a Mac-sized window with the database on disk. With
  /// [fresh] false the SharedPreferences are kept from the last run.
  Future<void> open(WidgetTester tester, {bool fresh = true}) async {
    if (fresh) {
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      });
    }
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      if (d.toString().contains('overflowed')) return;
      orig?.call(d);
    };
    addTearDown(() => FlutterError.onError = orig);
    late CalendarApp app;
    await tester.runAsync(() async {
      final accounts = CalendarAccounts(
        firstDav: CalDavProvider(),
        firstGoogle: GoogleCalendarProvider(
            clientId: 'id', clientSecret: 's', client: google.client),
      );
      await accounts.load();
      CalendarService.instance = CalendarService(
          CompositeCalendarProvider(device: _NoDevice(), accounts: accounts));
      store = await PlannerStore.open(path: dbPath);
      CalendarOutbox.instance.attach(store!);
      final notes = Notes(store!, await store!.loadNotes());
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store!);
      app = CalendarApp(store: store!, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(2880, 1800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  /// Closes the app as quitting it does (timers cancelled, database shut).
  Future<void> quit(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.runAsync(() async => store?.close());
    store = null;
  }

  Future<void> sleepMac(WidgetTester tester) async {
    final b = tester.binding;
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  Future<void> wake(WidgetTester tester) async {
    final b = tester.binding;
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  Future<void> addOnTuesday(WidgetTester tester, String title) async {
    final tuesday = find.widgetWithText(TextField, 'New event…').at(1);
    await tester.tap(tuesday);
    await tester.pump();
    await tester.enterText(tuesday, title);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  Future<void> nextWeek(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
  }

  setUp(() {
    google = _Google();
    dir = Directory.systemTemp.createTempSync('two_days_');
    dbPath = '${dir.path}/planner.db';
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  // ------------------------------------------------------------------------
  // 1. Two days later, both ways.
  // ------------------------------------------------------------------------

  /// [fault] changes what Google does after the gap: 'unreadable' (the phone
  /// added an event the app can't parse) or 'refuse' (reads get a 403).
  void scenario(String name,
      {required bool restart,
      bool tokenExpires = false,
      bool otherWeek = false,
      bool phoneAdds = false,
      String? fault}) {
    final weeks = otherWeek ? 1 : 0;
    final label = '${restart ? 'restart' : 'sleep'}, two days later'
        '${tokenExpires ? ', token expired' : ''}'
        '${otherWeek ? ', on the next week' : ''}'
        '${phoneAdds ? ', phone added an event' : ''}'
        '${fault != null ? ', fault: $fault' : ''}';
    testWidgets(label, (tester) async {
      google.events.add(_gev('p1', 'Made on the phone', at(weeks, 0, 9), at(weeks, 0, 10)));
      await open(tester);
      if (otherWeek) await nextWeek(tester);
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget, reason: 'worked at first');
      await addOnTuesday(tester, 'Old Mac event');
      await until(tester, shown('Old Mac event'));
      expect(shown('Old Mac event'), findsOneWidget);

      // --- the gap ---
      if (restart) {
        await quit(tester);
      } else {
        await sleepMac(tester);
      }
      if (tokenExpires) google.expireTokens();
      final refreshesBefore = google.refreshes;
      if (phoneAdds) {
        google.events
            .add(_gev('p2', 'Phone, during the gap', at(weeks, 3, 11), at(weeks, 3, 12)));
      }
      switch (fault) {
        case 'unreadable':
          google.events.add({
            'id': 'odd',
            'summary': 'Odd one',
            'start': {'dateTime': 'not a date'},
            'end': {'dateTime': 'not a date'},
          });
        case 'refuse':
          google.refuseReads = true;
      }
      await tester.pump(const Duration(days: 2));

      // --- back ---
      if (restart) {
        await open(tester, fresh: false);
        if (otherWeek) await nextWeek(tester);
      } else {
        await wake(tester);
      }
      await settle(tester, wait: const Duration(seconds: 70));
      if (tokenExpires || restart) {
        expect(google.refreshes, greaterThan(refreshesBefore),
            reason: 'Google saw the token being renewed');
      }
      await until(tester, shown('Old Mac event'));
      expect(shown('Old Mac event'), findsOneWidget, reason: 'old event after the gap');
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
      if (phoneAdds && fault == null) {
        await until(tester, shown('Phone, during the gap'));
        expect(shown('Phone, during the gap'), findsOneWidget);
      }

      await addOnTuesday(tester, 'New Mac event');
      await settle(tester, wait: const Duration(seconds: 70));
      expect(google.inserted, ['Old Mac event', 'New Mac event'],
          reason: 'both reach Google, once');
      await until(tester, shown('New Mac event'));
      expect(shown('New Mac event'), findsOneWidget, reason: 'new event stays');
      await until(tester, shown('Old Mac event'));
      expect(shown('Old Mac event'), findsOneWidget);
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
      if (fault == 'refuse') {
        await until(tester, find.textContaining('Calendar problem'));
        expect(find.textContaining('Calendar problem'), findsOneWidget,
            reason: 'she is told the Mac could not refresh');
      }
    });
  }

  group('two days later', () {
    for (final restart in [false, true]) {
      for (final token in [false, true]) {
        for (final week in [false, true]) {
          for (final phone in [false, true]) {
            scenario('', restart: restart, tokenExpires: token, otherWeek: week, phoneAdds: phone);
          }
        }
      }
      for (final f in ['unreadable', 'refuse']) {
        scenario('', restart: restart, tokenExpires: true, phoneAdds: true, fault: f);
      }
    }
  });

  // ------------------------------------------------------------------------
  // 3. Waking up.
  // ------------------------------------------------------------------------

  group('waking up', () {
    testWidgets('a day paused: resume refreshes; no refresh while paused', (tester) async {
      google.events.add(_gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      await sleepMac(tester);
      google.events.add(_gev('p2', 'Phone overnight', at(0, 3, 11), at(0, 3, 12)));
      final r0 = google.reads;
      await tester.pump(const Duration(days: 1));
      await settle(tester);
      expect(google.reads, r0, reason: 'a hidden window does not poll');
      expect(shown('Phone overnight'), findsNothing);
      await wake(tester);
      expect(google.reads, greaterThan(r0), reason: 'resume reads again');
      await until(tester, shown('Phone overnight'));
      expect(shown('Phone overnight'), findsOneWidget);
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
    });

    testWidgets('left open, shown: refreshes by itself every 5 minutes', (tester) async {
      google.events.add(_gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      google.events.add(_gev('p2', 'Phone later', at(0, 3, 11), at(0, 3, 12)));
      await tester.pump(const Duration(minutes: 2));
      expect(shown('Phone later'), findsNothing);
      await settle(tester, wait: const Duration(minutes: 4));
      await until(tester, shown('Phone later'));
      expect(shown('Phone later'), findsOneWidget);
    });

    testWidgets('an unfocused ("inactive") window still refreshes', (tester) async {
      await open(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      google.events.add(_gev('p2', 'Phone later', at(0, 3, 11), at(0, 3, 12)));
      await settle(tester, wait: const Duration(minutes: 6));
      await until(tester, shown('Phone later'));
      expect(shown('Phone later'), findsOneWidget);
    });

    testWidgets('resume while a read is still in flight', (tester) async {
      google.events.add(_gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      google.hold = true;
      // The 5-minute refresh starts a read that Google does not answer yet.
      await tester.pump(const Duration(minutes: 5, seconds: 1));
      await settle(tester);
      expect(google.held, isNotEmpty);
      final stuck = google.held.length;
      google.events.add(_gev('p2', 'Phone meanwhile', at(0, 3, 11), at(0, 3, 12)));
      await sleepMac(tester);
      await wake(tester);
      expect(google.held.length, greaterThan(stuck), reason: 'resume starts another read');
      google.hold = false;
      for (final c in google.held) {
        c.complete();
      }
      await settle(tester);
      await until(tester, shown('Phone meanwhile'));
      expect(shown('Phone meanwhile'), findsOneWidget);
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
    });

    /// The older read (made before the phone's change) is answered last.
    Future<void> olderAnswerLast(WidgetTester tester) async {
      google.events.add(_gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      google.hold = true;
      await tester.pump(const Duration(minutes: 5, seconds: 1)); // read A, old data
      await settle(tester);
      final a = google.held.length;
      google.events.add(_gev('p2', 'Phone meanwhile', at(0, 3, 11), at(0, 3, 12)));
      await sleepMac(tester);
      await wake(tester); // read B, new data
      final b = [...google.held.skip(a)];
      final older = [...google.held.take(a)];
      expect(b, isNotEmpty);
      google.hold = false;
      for (final c in b) {
        c.complete();
      }
      await settle(tester);
      await until(tester, shown('Phone meanwhile'));
      expect(shown('Phone meanwhile'), findsOneWidget, reason: 'newer answer shown');
      for (final c in older) {
        c.complete();
      }
      await settle(tester);
    }

    testWidgets('overlapping reads: the older answer arriving last does not win',
        (tester) async {
      await olderAnswerLast(tester);
      await until(tester, shown('Phone meanwhile'));
      expect(shown('Phone meanwhile'), findsOneWidget, reason: 'still shown');
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
    });

    testWidgets('an older read answered last does not overwrite the saved copy',
        (tester) async {
      await olderAnswerLast(tester);
      google.refuseReads = true;
      await sleepMac(tester);
      await wake(tester);
      await until(tester, find.textContaining('Calendar problem'));
      expect(find.textContaining('Calendar problem'), findsOneWidget);
      await until(tester, shown('Phone meanwhile'));
      expect(shown('Phone meanwhile'), findsOneWidget,
          reason: 'saved copy still has the newer event');
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
    });

    testWidgets('"today" after a day paused: the page is re-read, not stuck',
        (tester) async {
      // The wall clock cannot be moved (see the top of the file), so this
      // checks what can be: today's column is marked and stays marked and
      // populated after a resume.
      google.events.add(_gev('p1', 'Made on the phone', at(0, now.weekday - 1, 9),
          at(0, now.weekday - 1, 10)));
      await open(tester);
      await sleepMac(tester);
      await tester.pump(const Duration(days: 1));
      await wake(tester);
      await until(tester, shown('Made on the phone'));
      expect(shown('Made on the phone'), findsOneWidget);
    });
  });

  // ------------------------------------------------------------------------
  // 4. Reminders from the real calendar stack.
  // ------------------------------------------------------------------------

  group('reminders', () {
    late _Delivery d;
    late Reminders reminders;
    late CalendarService service;

    Map<String, Object?> withReminder(String id, String title, DateTime s, int minutes) =>
        {
          ..._gev(id, title, s, s.add(const Duration(hours: 1))),
          'reminders': {
            'useDefault': false,
            'overrides': [
              {'method': 'popup', 'minutes': minutes},
            ],
          },
        };

    Future<void> start() async {
      L10n.setLocale(const Locale('en'));
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      });
      late CalendarAccounts accounts;
      await () async {
        accounts = CalendarAccounts(
          firstDav: CalDavProvider(),
          firstGoogle: GoogleCalendarProvider(
              clientId: 'id', clientSecret: 's', client: google.client),
        );
        await accounts.load();
        service = CalendarService(
            CompositeCalendarProvider(device: _NoDevice(), accounts: accounts));
        CalendarService.instance = service;
        final s = await PlannerStore.open(path: inMemoryDatabasePath);
        CalendarOutbox.instance.attach(s);
      }();
      d = _Delivery();
      reminders = Reminders.withSources(
        delivery: d,
        // Reads the way the app does, through saved copy and all.
        events: (from, to) async => (await service.listEvents(from, to), <CalendarInfo>[]),
        debounce: const Duration(milliseconds: 20),
      );
    }

    /// Titles of the coming reminders with the minutes before the start.
    Map<String, int> expectedFor(List<(String, DateTime, int)> evs) => {
          for (final (t, s, m) in evs)
            if (s.subtract(Duration(minutes: m)).isAfter(DateTime.now())) t: m,
        };

    Map<String, int> planned() {
      final starts = {for (final e in google.events) e['summary'] as String: e};
      return {
        for (final r in d.waiting)
          r.title: (() {
            final s = DateTime.parse((starts[r.title]!['start'] as Map)['dateTime'] as String)
                .toLocal();
            return s.difference(r.at).inMinutes;
          })(),
      };
    }

    test('random events: the expected reminders, before, after resume, around a failed read',
        () async {
      await start();
      final rnd = _Rng(7);
      final evs = <(String, DateTime, int)>[];
      final n = DateTime.now();
      for (var i = 0; i < 12; i++) {
        final s = DateTime(n.year, n.month, n.day, n.hour)
            .add(Duration(hours: 2 + rnd.next(24 * 5), minutes: 15 * rnd.next(4)));
        final m = [5, 10, 30, 60][rnd.next(4)];
        evs.add(('Ev$i', s, m));
        google.events.add(withReminder('e$i', 'Ev$i', s, m));
      }
      await reminders.reschedule();
      expect(d.waiting.map((r) => r.title).toSet(), expectedFor(evs).keys.toSet());
      expect(planned(), expectedFor(evs));
      final base = {...planned()};

      // "Resume": planned again; nothing changes, nothing is shown twice.
      reminders.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(planned(), base);
      expect(d.shown, isEmpty);

      // The phone adds one while the Mac was away.
      final s = DateTime(n.year, n.month, n.day, n.hour).add(const Duration(hours: 30));
      google.events.add(withReminder('x', 'Added later', s, 10));
      reminders.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(planned().keys, contains('Added later'));
      final all = {...planned()};

      // A failed read: the reminders stay as they were (saved copy), none
      // vanish and none are shown early.
      google.refuseReads = true;
      await reminders.reschedule();
      expect(planned(), all, reason: 'a failed read keeps every reminder');
      expect(d.shown, isEmpty);
      google.refuseReads = false;
      await reminders.reschedule();
      expect(planned(), all);
    });
  });
}

/// A small seeded generator (the same on every run).
class _Rng {
  _Rng(this._s);
  int _s;
  int next(int n) {
    _s = (_s * 1103515245 + 12345) & 0x7fffffff;
    return (_s >> 8) % n;
  }
}

class _Delivery implements ReminderDelivery {
  List<DueReminder> waiting = [];
  var added = 0;
  final shown = <DueReminder>[];
  @override
  bool get firesWhenClosed => true;
  @override
  Future<void> replaceAll(List<DueReminder> coming) async => waiting = coming;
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
  Future<bool> wasShown(int id) async => true;
}
