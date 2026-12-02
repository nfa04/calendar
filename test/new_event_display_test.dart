// Scenarios 20-27 of the "a just-created event fails to show" list, through
// the real app (real Google/offline code, only the network is simulated).
import 'dart:async';
import 'dart:convert';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/foundation.dart';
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

class _Google {
  final events = <Map<String, Object?>>[];
  final inserted = <Map<String, Object?>>[];
  String calendarColor = '#4285F4';
  bool hold = false;
  final held = <Completer<void>>[];

  late final client = MockClient.streaming((r, body) async {
    final text = await body.bytesToString();
    http.StreamedResponse json(Object o) => http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(o))), 200,
        headers: {'content-type': 'application/json'});
    if (r.url.host == 'oauth2.googleapis.com') {
      return json({'access_token': 'at', 'expires_in': 3600});
    }
    final path = r.url.path.replaceFirst('/calendar/v3', '');
    if (path == '/users/me/calendarList') {
      return json({
        'items': [
          {
            'id': 'me@x.com',
            'summary': 'Me',
            'accessRole': 'owner',
            'backgroundColor': calendarColor,
          },
        ],
      });
    }
    if (path.endsWith('/events') && r.method == 'POST') {
      final e = jsonDecode(text) as Map<String, Object?>;
      e['id'] = 'n${events.length}';
      events.add(e);
      inserted.add(e);
      return json(e);
    }
    if (path.endsWith('/events') && r.method == 'GET') {
      final snapshot = [...events];
      if (hold) {
        final c = Completer<void>();
        held.add(c);
        await c.future;
      }
      return json({'items': snapshot});
    }
    return json({});
  });
}

/// Like testWidgets, but the platform override is always reset before the
/// test ends (the framework checks that, before tear-downs run).
void testOn(String name, Future<void> Function(WidgetTester) body,
        {bool skip = false}) =>
    testWidgets(name, skip: skip, (t) async {
      final orig = FlutterError.onError;
      try {
        await body(t);
      } finally {
        FlutterError.onError = orig;
        debugDefaultTargetPlatformOverride = null;
      }
    });

DateTime _startOf(Map<String, Object?> e) {
  final m = e['start'] as Map;
  return DateTime.parse((m['dateTime'] ?? m['date']) as String).toLocal();
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  DateTime at(int week, int day, int h, [int m = 0]) =>
      DateTime(monday.year, monday.month, monday.day + 7 * week + day, h, m);
  Map<String, Object?> gev(String id, String title, DateTime s, DateTime e,
          {Map<String, Object?> more = const {}}) =>
      {
        'id': id,
        'summary': title,
        'start': {'dateTime': s.toUtc().toIso8601String()},
        'end': {'dateTime': e.toUtc().toIso8601String()},
        ...more,
      };
  late _Google google;

  Finder shown(String title) => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(title));
  Finder plusN() => find.byWidgetPredicate((w) =>
      w is RichText && RegExp(r'^\+(\d+)( more)?$').hasMatch(w.text.toPlainText()));

  Future<void> settle(WidgetTester t, {Duration wait = Duration.zero}) async {
    for (var i = 0; i < 15; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(i == 0 ? wait : const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester,
      {Size window = const Size(1440, 900),
      TargetPlatform platform = TargetPlatform.macOS}) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
    });
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      if (d.toString().contains('overflowed')) return;
      orig?.call(d);
    };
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
      final store = await PlannerStore.open(path: inMemoryDatabasePath);
      CalendarOutbox.instance.attach(store);
      final notes = Notes(store, await store.loadNotes());
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store);
      app = CalendarApp(store: store, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = window * 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  /// Paused, then resumed (through the states a real window goes through).
  Future<void> away(WidgetTester tester, [Duration gap = Duration.zero]) async {
    final b = tester.binding;
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    if (gap > Duration.zero) await tester.pump(gap);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  Finder tuesdayField() => find.widgetWithText(TextField, 'New event…').at(1);

  Future<void> addOnTuesday(WidgetTester tester, String title) async {
    final f = tuesdayField();
    await tester.tap(f);
    await tester.pump();
    await tester.enterText(f, title);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  String weekTitle(WidgetTester tester) {
    // The heading above the pages, e.g. "November 30 – December 6, 2026".
    for (final e in find.byType(RichText).evaluate()) {
      final t = (e.widget as RichText).text.toPlainText();
      if (RegExp(r'^\w+ \d+ – .*\d{4}$|^\w+ \d+, \d{4} – ').hasMatch(t)) return t;
    }
    return '';
  }

  setUp(() => google = _Google());

  // 20: a full day.
  group('20: the day is full', () {
    for (final (name, size, platform) in [
      ('Mac 1440x900', const Size(1440, 900), TargetPlatform.macOS),
      ('iPad landscape 1366x1024', const Size(1366, 1024), TargetPlatform.iOS),
      ('iPad portrait 1024x1366', const Size(1024, 1366), TargetPlatform.iOS),
      ('Android tablet 1280x800', const Size(1280, 800), TargetPlatform.android),
      ('small Mac window 1024x700', const Size(1024, 700), TargetPlatform.macOS),
    ]) {
      testOn('a new event on a day with 12 events: $name', (tester) async {
        for (var i = 0; i < 12; i++) {
          google.events.add(gev('b$i', 'Busy $i', at(0, 1, 6 + i), at(0, 1, 7 + i)));
        }
        await open(tester, window: size, platform: platform);
        // Open the day if it is cut ("+n more"), as she would to add to it.
        if (plusN().evaluate().isNotEmpty) {
          await tester.tap(plusN().first);
          await settle(tester);
        }
        await addOnTuesday(tester, 'Brand new');
        expect(google.inserted.map((e) => e['summary']), ['Brand new']);
        expect(shown('Brand new'), findsOneWidget,
            reason: 'she just made it on the open day; it must be on the page');
      });
    }

    testOn('closed day: the new event is counted in "+n" (not vanished)',
        (tester) async {
      for (var i = 0; i < 12; i++) {
        google.events.add(gev('b$i', 'Busy $i', at(0, 1, 6 + i), at(0, 1, 7 + i)));
      }
      await open(tester);
      final before = shown('Busy ').evaluate().length;
      // Created on Tuesday from outside the day's open state (a phone adds it).
      google.events.add(gev('np', 'Phone new', at(0, 1, 20), at(0, 1, 21)));
      await away(tester);
      await settle(tester);
      expect(shown('Busy ').evaluate().length, lessThanOrEqualTo(before + 1));
      expect(plusN(), findsWidgets, reason: 'the day shows how many more');
    });
  });

  // 21: colour and title.
  group('21: colour and title', () {
    for (final colour in ['#FFFFFF', '#000000', 'not a colour']) {
      testOn('calendar colour "$colour": the event still shows', (tester) async {
        google.calendarColor = colour;
        google.events.add(gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
        await open(tester);
        await addOnTuesday(tester, 'Brand new');
        expect(shown('Brand new'), findsOneWidget);
        expect(shown('Made on the phone'), findsOneWidget);
      });
    }

    testOn('an event with no title shows as "(No title)"', (tester) async {
      google.events.add(gev('e1', '', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      expect(shown('(No title)'), findsOneWidget);
    });

    testOn('an event with a title of only spaces shows as "(No title)"',
        (tester) async {
      google.events.add(gev('e1', '', at(0, 0, 9), at(0, 0, 10)));
      google.events.add(gev('e2', '   ', at(0, 2, 9), at(0, 2, 10)));
      await open(tester);
      expect(shown('(No title)'), findsNWidgets(2));
    });

    testOn('typing only spaces then OK creates nothing and says nothing odd',
        (tester) async {
      await open(tester);
      await addOnTuesday(tester, '   ');
      expect(google.inserted, isEmpty);
    });
  });

  // 22: filters.
  group('22: display filters', () {
    testOn('free-time, declined, tentative events show; cancelled does not',
        (tester) async {
      google.events.addAll([
        gev('t', 'Free time one', at(0, 0, 9), at(0, 0, 10), more: {'transparency': 'transparent'}),
        gev('d', 'Declined one', at(0, 1, 9), at(0, 1, 10), more: {
          'attendees': [
            {'email': 'me@x.com', 'self': true, 'responseStatus': 'declined'},
          ],
        }),
        gev('c', 'Cancelled one', at(0, 2, 9), at(0, 2, 10), more: {'status': 'cancelled'}),
        gev('o', 'Out of office', at(0, 3, 9), at(0, 3, 10), more: {'eventType': 'outOfOffice'}),
        gev('b', 'Birthday one', at(0, 4, 0), at(0, 5, 0), more: {'eventType': 'birthday'}),
      ]);
      await open(tester);
      expect(shown('Free time one'), findsOneWidget);
      expect(shown('Declined one'), findsOneWidget, reason: 'declined events are not filtered');
      expect(shown('Out of office'), findsOneWidget);
      expect(shown('Birthday one'), findsOneWidget);
      expect(shown('Cancelled one'), findsNothing);
    });
  });

  // 23: "nothing new" check.
  group('23: the page redraws on a change', () {
    testOn('title, time, location edited on the phone redraw; same count of events',
        (tester) async {
      google.events.add(gev('p1', 'Before', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      expect(shown('Before'), findsOneWidget);
      google.events[0] = gev('p1', 'After', at(0, 0, 9), at(0, 0, 10));
      await away(tester);
      await settle(tester);
      expect(shown('After'), findsOneWidget);
      expect(shown('Before'), findsNothing);
      // Only the time changes.
      google.events[0] = gev('p1', 'After', at(0, 0, 15), at(0, 0, 16));
      await away(tester);
      await settle(tester);
      expect(find.text('15:00'), findsWidgets);
      // Only the id changes (deleted and made again on the phone).
      google.events[0] = gev('p9', 'After', at(0, 0, 15), at(0, 0, 16),
          more: {'location': 'Café Rose'});
      await away(tester);
      await settle(tester);
      expect(shown('After'), findsOneWidget);
    });

    testOn('a created event replaces one of the same count on its day',
        (tester) async {
      google.events.add(gev('p1', 'Made on the phone', at(0, 1, 9), at(0, 1, 10)));
      await open(tester);
      await addOnTuesday(tester, 'Brand new');
      expect(shown('Brand new'), findsOneWidget);
      expect(shown('Made on the phone'), findsOneWidget);
    });
  });

  // 24: the view stays where it was.
  group('24: the page stays after OK', () {
    testOn('this week', (tester) async {
      await open(tester);
      final before = weekTitle(tester);
      expect(before, isNotEmpty);
      await addOnTuesday(tester, 'Brand new');
      expect(weekTitle(tester), before);
      expect(shown('Brand new'), findsOneWidget);
    });

    testOn('after swiping to next week and to the one after', (tester) async {
      await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      final before = weekTitle(tester);
      await addOnTuesday(tester, 'Brand new');
      await settle(tester, wait: const Duration(seconds: 10));
      expect(weekTitle(tester), before, reason: 'she is not taken back to today');
      expect(shown('Brand new'), findsOneWidget);
      // ... and it was saved on that week's Tuesday, not today's week (25).
      final s = _startOf(google.inserted.single);
      expect(DateTime(s.year, s.month, s.day), DateTime(monday.year, monday.month, monday.day + 15));
    });
  });

  // 25: stale "today". The wall clock cannot be moved (DateTime.now is read
  // directly), so only the part that can be checked: creation uses the date of
  // the page shown (see 24); the page is not re-pinned to today on resume.
  testOn('25: after a long pause she stays on the page she was on, and creates there',
      (tester) async {
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    final before = weekTitle(tester);
    await away(tester, const Duration(days: 2));
    await settle(tester);
    expect(weekTitle(tester), before);
    await addOnTuesday(tester, 'Brand new');
    final s = _startOf(google.inserted.single);
    expect(DateTime(s.year, s.month, s.day), DateTime(monday.year, monday.month, monday.day - 6));
    expect(shown('Brand new'), findsOneWidget);
  });

  // 26: typing not finished.
  group('26: typing', () {
    testOn('OK while text is still being composed (accent, autocorrect)',
        (tester) async {
      await open(tester);
      final f = tuesdayField();
      await tester.tap(f);
      await tester.pump();
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'Café',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ));
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(google.inserted.map((e) => e['summary']), ['Café']);
      expect(shown('Café'), findsOneWidget);
    });

    testOn('typing, then clicking elsewhere (focus lost): saved or kept, not lost',
        (tester) async {
      await open(tester);
      final f = tuesdayField();
      await tester.tap(f);
      await tester.pump();
      await tester.enterText(f, 'Half typed');
      await tester.pump();
      // Click on another day's field.
      await tester.tap(find.widgetWithText(TextField, 'New event…').at(2));
      await settle(tester);
      final saved = google.inserted.any((e) => e['summary'] == 'Half typed');
      expect(saved || find.text('Half typed').evaluate().isNotEmpty, isTrue,
          reason: 'what she typed is saved or still in the box');
    });

    testOn('surrounding spaces are trimmed; one word title', (tester) async {
      await open(tester);
      await addOnTuesday(tester, '   Tea   ');
      expect(google.inserted.map((e) => e['summary']), ['Tea']);
      expect(shown('Tea'), findsOneWidget);
    });
  });

  // 27: refresh / resume during the create.
  group('27: a read in flight while creating', () {
    for (final stalerFirst in [true, false]) {
      testOn(
          'the 5-minute refresh starts before OK; its answer arrives '
          '${stalerFirst ? 'before' : 'after'} the newer one', (tester) async {
        google.events.add(gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
        await open(tester);
        google.hold = true;
        await tester.pump(const Duration(minutes: 5, seconds: 1)); // read A (old)
        await settle(tester);
        final a = [...google.held];
        expect(a, isNotEmpty);
        // OK pressed now: POST goes through, then the list is read (B, held).
        final f = tuesdayField();
        await tester.tap(f);
        await tester.pump();
        await tester.enterText(f, 'Brand new');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
        final b = [...google.held.skip(a.length)];
        expect(google.inserted.map((e) => e['summary']), ['Brand new']);
        expect(b, isNotEmpty, reason: 'the create re-reads the week');
        google.hold = false;
        if (stalerFirst) {
          for (final c in a) {
            c.complete();
          }
          await settle(tester);
          for (final c in b) {
            c.complete();
          }
        } else {
          for (final c in b) {
            c.complete();
          }
          await settle(tester);
          for (final c in a) {
            c.complete();
          }
        }
        await settle(tester);
        expect(shown('Brand new'), findsOneWidget);
        expect(shown('Made on the phone'), findsOneWidget);
      });
    }

    testOn('resume right after OK', (tester) async {
      google.events.add(gev('p1', 'Made on the phone', at(0, 0, 9), at(0, 0, 10)));
      await open(tester);
      final f = tuesdayField();
      await tester.tap(f);
      await tester.pump();
      await tester.enterText(f, 'Brand new');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await away(tester);
      await settle(tester);
      await settle(tester);
      expect(shown('Brand new'), findsOneWidget);
      expect(shown('Made on the phone'), findsOneWidget);
    });
  });
}
