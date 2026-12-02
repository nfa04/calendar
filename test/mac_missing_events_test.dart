// The reported bug, end to end through the real app: on a Mac, signed in to
// Google, events made in the app reach Google (a phone shows them) but the
// Mac doesn't show them. Real Google and CalDAV code; only the network is
// simulated. Each scenario is a way this could happen.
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
import 'package:flutter/material.dart';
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

/// An answer whose headers arrive and whose body never ends: a connection
/// that died while the computer slept.
http.StreamedResponse _stalled(int status) =>
    http.StreamedResponse(StreamController<List<int>>().stream, status);

/// Google Calendar with her own calendar, holding what was added to it.
class _Google {
  final events = <Map<String, Object?>>[];
  final inserted = <String>[];

  /// Event reads stall (writes still work).
  bool stallReads = false;

  /// Event reads are refused (Google rate-limiting, say).
  bool refuseReads = false;

  /// The next event read fails at once: a kept-alive connection the network
  /// dropped while the computer slept.
  bool dropNextRead = false;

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
      if (stallReads) return _stalled(200);
      if (dropNextRead) {
        dropNextRead = false;
        throw http.ClientException('Connection reset by peer', r.url);
      }
      if (refuseReads) {
        return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'error': {'code': 403, 'message': 'Rate Limit Exceeded'},
            }))),
            403,
            headers: {'content-type': 'application/json'});
      }
      return json({'items': events});
    }
    return json({});
  });
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  late _Google google;

  /// [title] drawn on the page as an event, not text still in an input box.
  Finder shown(String title) => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(title));

  /// Lets real I/O (the database) and simulated time move on.
  Future<void> settle(WidgetTester t, {Duration wait = Duration.zero}) async {
    for (var i = 0; i < 15; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(i == 0 ? wait : const Duration(milliseconds: 100));
    }
  }

  /// The app on a Mac-sized window, signed in to Google (and to a CalDAV
  /// account answering with [dav], if given).
  Future<void> open(WidgetTester tester,
      {http.Client? dav, Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues({
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
      if (dav != null) ...{
        'caldav_url': 'https://caldav.icloud.example/',
        'caldav_user': 'her',
        'caldav_pass': 'x',
      },
      ...prefs,
    });
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      if (d.toString().contains('overflowed')) return; // wide test font
      orig?.call(d);
    };
    addTearDown(() => FlutterError.onError = orig);
    late CalendarApp app;
    await tester.runAsync(() async {
      final accounts = CalendarAccounts(
        firstDav: CalDavProvider(client: dav),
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
    tester.view.physicalSize = const Size(2880, 1800); // a MacBook window
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await settle(tester);
  }

  /// Types an event into Tuesday, as she would.
  Future<void> addOnTuesday(WidgetTester tester, String title) async {
    final tuesday = find.widgetWithText(TextField, 'New event…').at(1);
    await tester.tap(tuesday);
    await tester.pump();
    await tester.enterText(tuesday, title);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  setUp(() {
    google = _Google()
      ..events.add({
        'id': 'p1',
        'summary': 'Made on the phone',
        'start': {'dateTime': monday.add(const Duration(hours: 9)).toUtc().toIso8601String()},
        'end': {'dateTime': monday.add(const Duration(hours: 10)).toUtc().toIso8601String()},
      });
  });

  testWidgets('nothing goes wrong: her events, new ones and the phone\'s all show',
      (tester) async {
    await open(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'what she had');

    await addOnTuesday(tester, 'Made on the Mac');
    expect(google.inserted, ['Made on the Mac'], reason: 'it reaches Google');
    expect(shown('Made on the Mac'), findsOneWidget, reason: 'and shows at once');

    // Added on the phone later; the Mac is left open, untouched.
    google.events.add({
      'id': 'p2',
      'summary': 'Added on the phone later',
      'start': {'date': _date(monday.add(const Duration(days: 3)))},
      'end': {'date': _date(monday.add(const Duration(days: 4)))},
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(tester, wait: const Duration(minutes: 5, seconds: 1));
    expect(shown('Added on the phone later'), findsOneWidget,
        reason: 'appears without her doing anything');
    expect(shown('Made on the Mac'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);

    expect(find.textContaining('Calendar problem'), findsNothing,
        reason: 'no error when nothing is wrong');
  });

  testWidgets('with a second account (iCloud) whose server stalls', (tester) async {
    await open(tester,
        dav: MockClient.streaming((r, body) async => _stalled(207)));
    await settle(tester, wait: const Duration(seconds: 70));
    await addOnTuesday(tester, 'Made on the Mac');
    await settle(tester, wait: const Duration(seconds: 70));

    expect(google.inserted, ['Made on the Mac'], reason: 'it reaches Google');
    expect(shown('Made on the Mac'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
  });

  testWidgets('worked at first, then Google answers stall (the Mac slept)', (tester) async {
    await open(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'worked at first');

    google.stallReads = true;
    await addOnTuesday(tester, 'Made on the Mac');
    await settle(tester, wait: const Duration(seconds: 70));

    expect(google.inserted, ['Made on the Mac'], reason: 'it reaches Google');
    expect(shown('Made on the Mac'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
    expect(find.textContaining('Calendar problem'), findsOneWidget,
        reason: 'she is told the Mac could not refresh');
  });

  testWidgets('her calendar is switched off on the Mac', (tester) async {
    await open(tester, prefs: {
      'hidden_calendar_ids': ['google:me@x.com'],
    });
    await addOnTuesday(tester, 'Made on the Mac');

    expect(google.inserted, ['Made on the Mac'], reason: 'it reaches Google');
    expect(find.textContaining('switched off on this device'), findsOneWidget,
        reason: 'she is told why it is not shown');
    await tester.tap(find.text('Show it'));
    await settle(tester);
    expect(shown('Made on the Mac'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
  });

  /// After a day away: the Mac worked, then Google's answers go wrong in
  /// [breakIt]. She adds an event; everything must stay on the page.
  Future<void> afterADay(WidgetTester tester, void Function() breakIt) async {
    await open(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'worked at first');
    breakIt();
    await addOnTuesday(tester, 'Made on the Mac');
    await settle(tester, wait: const Duration(seconds: 70));

    expect(google.inserted, ['Made on the Mac'], reason: 'it reaches Google');
    expect(shown('Made on the Mac'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
  }

  testWidgets('the phone added an event the app cannot read', (tester) async {
    await afterADay(tester, () {
      google.events.add({
        'id': 'odd',
        'summary': 'Odd one',
        'start': {'dateTime': 'not a date'},
        'end': {'dateTime': 'not a date'},
      });
    });
  });

  testWidgets('Google refuses reads for a while', (tester) async {
    await afterADay(tester, () => google.refuseReads = true);
    expect(find.textContaining('Calendar problem'), findsOneWidget,
        reason: 'she is told the Mac could not refresh');
  });

  testWidgets('the connection died while the Mac slept', (tester) async {
    await afterADay(tester, () => google.dropNextRead = true);
  });
}

String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
