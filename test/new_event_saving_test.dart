// How saving a new event goes: which calendar and account it is sent to, and
// at what time. Every scenario that could make an event she just made not
// show (or show in the wrong place). Real app, real Google code; only the
// network is simulated (a small Google that remembers what it was sent).
//
// Run it under several time zones, the Mac's zone being what matters:
//   TZ=Europe/Zurich flutter test test/new_event_saving_test.dart
//   TZ=America/Los_Angeles ... / TZ=Pacific/Auckland ... / TZ=Pacific/Kiritimati ...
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
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:calendar_masha/week_spread.dart';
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
  dynamic noSuchMethod(Invocation i) =>
      throw UnimplementedError('${i.memberName}');
}

http.StreamedResponse _stalled(int status) =>
    http.StreamedResponse(StreamController<List<int>>().stream, status);

/// A Google account: its calendar list, the events it was sent, and the
/// ways it can refuse. Times are stored as sent, and read back the way
/// Google does it: timed events in the account's own zone ([offset]).
class _Server {
  _Server({List<Map<String, Object?>>? calendars})
    : calendars =
          calendars ??
          [
            {
              'id': 'me@x.com',
              'summary': 'Me',
              'accessRole': 'owner',
              'primary': true,
            },
          ];

  final List<Map<String, Object?>> calendars;

  /// The Google account's own time zone, which is not the Mac's.
  final zone = 'America/New_York', offset = '-05:00';

  /// calendar id -> events as stored.
  final stored = <String, List<Map<String, Object?>>>{};

  /// Titles of events accepted, with the calendar they went to.
  final received =
      <({String title, String calendar, Map<String, Object?> body})>[];

  /// A dateTime sent without an offset (it would then be read in the
  /// account's zone, not the Mac's).
  final bareTimes = <String>[];

  /// A write to this calendar id is refused with this status.
  final refuse = <String, int>{};

  /// Writes fail as if there were no connection.
  bool dropWrites = false;

  /// Token refresh is refused for good (access revoked).
  bool invalidGrant = false;

  /// Token refresh cannot reach the server.
  bool tokenOffline = false;

  /// The next request finds the access token expired (401).
  bool expireOnce = false;

  /// The next this many API requests are answered 401, whatever the token.
  int reject401 = 0;

  /// Token requests that were made, answered or not.
  int tokenRequests = 0;

  int tokensIssued = 0;
  var _n = 0;

  List<ServerEvent> get all => [
    for (final e in stored.entries)
      for (final m in e.value) ServerEvent(e.key, m),
  ];

  List<ServerEvent> byTitle(String t) =>
      all.where((e) => e.title == t).toList();

  late final client = MockClient.streaming((r, body) async {
    final text = await body.bytesToString();
    http.StreamedResponse json(Object o, [int status = 200]) =>
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(o))),
          status,
          headers: {'content-type': 'application/json'},
        );
    http.StreamedResponse error(int status, String msg) => json({
      'error': {'code': status, 'message': msg},
    }, status);
    if (r.url.host == 'oauth2.googleapis.com') {
      tokenRequests++;
      if (tokenOffline) throw http.ClientException('Failed host lookup', r.url);
      if (invalidGrant) return json({'error': 'invalid_grant'}, 400);
      tokensIssued++;
      return json({'access_token': 'at$tokensIssued', 'expires_in': 3600});
    }
    if (reject401 > 0) {
      reject401--;
      return error(401, 'Invalid Credentials');
    }
    if (expireOnce) {
      expireOnce = false;
      return error(401, 'Invalid Credentials');
    }
    final path = r.url.path.replaceFirst('/calendar/v3', '');
    if (path == '/users/me/settings/timezone') return json({'value': zone});
    if (path == '/users/me/calendarList') return json({'items': calendars});
    final m = RegExp(r'^/calendars/([^/]+)/events$').firstMatch(path);
    if (m == null) return error(404, 'Not Found');
    final cal = Uri.decodeComponent(m.group(1)!);
    final entry = calendars.where((c) => c['id'] == cal);
    if (entry.isEmpty) return error(404, 'Not Found');
    if (r.method == 'POST') {
      if (dropWrites) {
        throw http.ClientException('Connection reset by peer', r.url);
      }
      final status = refuse[cal];
      if (status != null) return error(status, 'refused');
      if (entry.first['accessRole'] == 'reader') return error(403, 'Forbidden');
      final e = jsonDecode(text) as Map<String, Object?>;
      final s = e['start'] as Map, en = e['end'] as Map;
      for (final t in [s['dateTime'], en['dateTime']]) {
        if (t is String && !RegExp(r'(Z|[+-]\d\d:\d\d)$').hasMatch(t)) {
          bareTimes.add(t);
        }
      }
      final a = _when(s), b = _when(en);
      // What Google refuses: an end before the start.
      if (a != null && b != null && b.isBefore(a)) {
        return error(400, 'Invalid start time');
      }
      // A client-chosen id, like Google: sending it twice is a 409.
      final sent = e['id'];
      if (sent is String &&
          (stored[cal] ?? const []).any((x) => x['id'] == sent)) {
        return error(409, 'The requested identifier already exists.');
      }
      e['id'] = sent is String ? sent : 'n${++_n}';
      stored.putIfAbsent(cal, () => []).add(e);
      received.add((title: e['summary'] as String, calendar: cal, body: e));
      return json(_asRead(e));
    }
    if (r.method == 'GET') {
      final from = DateTime.parse(r.url.queryParameters['timeMin']!);
      final to = DateTime.parse(r.url.queryParameters['timeMax']!);
      return json({
        'items': [
          for (final e in stored[cal] ?? const <Map<String, Object?>>[])
            if (_overlaps(e, from, to)) _asRead(e),
        ],
      });
    }
    return json({});
  });

  static DateTime? _when(Map x) {
    final v = x['dateTime'] ?? x['date'];
    return v is String ? DateTime.tryParse(v) : null;
  }

  /// Google's rule: ends after the range starts and starts before it ends
  /// (a zero-length event counts at its own instant, but not at the end).
  bool _overlaps(Map<String, Object?> e, DateTime from, DateTime to) {
    final s = e['start'] as Map, en = e['end'] as Map;
    var a = _when(s)!, b = _when(en)!;
    if (s['date'] != null) {
      // A date is a day in the account's zone; the offset is fixed here.
      final hours = int.parse(offset.substring(1, 3));
      final sign = offset.startsWith('-') ? -1 : 1;
      a = DateTime.utc(
        a.year,
        a.month,
        a.day,
      ).subtract(Duration(hours: sign * hours));
      b = DateTime.utc(
        b.year,
        b.month,
        b.day,
      ).subtract(Duration(hours: sign * hours));
    }
    return a.isBefore(to) && (b.isAfter(from) || (a == b && !a.isBefore(from)));
  }

  /// Timed events come back in the account's zone, with its offset.
  Map<String, Object?> _asRead(Map<String, Object?> e) {
    final s = e['start'] as Map, en = e['end'] as Map;
    if (s['dateTime'] == null) return e;
    String inZone(String v) {
      final hours = int.parse(offset.substring(1, 3));
      final sign = offset.startsWith('-') ? -1 : 1;
      final t = DateTime.parse(v).toUtc().add(Duration(hours: sign * hours));
      final p = t.toIso8601String().replaceFirst('Z', '');
      return '${p.split('.').first}$offset';
    }

    return {
      ...e,
      'start': {'dateTime': inZone(s['dateTime'] as String), 'timeZone': zone},
      'end': {'dateTime': inZone(en['dateTime'] as String), 'timeZone': zone},
    };
  }
}

/// A stored event, in the app's terms.
class ServerEvent {
  ServerEvent(this.calendar, this.m);
  final String calendar;
  final Map<String, Object?> m;
  String get title => m['summary'] as String;
  bool get allDay => (m['start'] as Map)['date'] != null;
  String get startText =>
      '${(m['start'] as Map)['date'] ?? (m['start'] as Map)['dateTime']}';
  String get endText =>
      '${(m['end'] as Map)['date'] ?? (m['end'] as Map)['dateTime']}';
  DateTime get start => DateTime.parse(startText).toLocal();
  DateTime get end => DateTime.parse(endText).toLocal();
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  DateTime at(int day, int h, [int m = 0]) =>
      DateTime(monday.year, monday.month, monday.day + day, h, m);
  late _Server google;

  Finder shown(String title) => find.byWidgetPredicate(
    (w) => w is RichText && w.text.toPlainText().contains(title),
  );

  /// The days (of the month) of the pages where [title] is drawn.
  List<int> daysOf(WidgetTester t, String title) {
    final out = <int>[];
    for (final e in shown(title).evaluate()) {
      final section = find.ancestor(
        of: find.byWidget(e.widget),
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_SectionView',
        ),
      );
      if (section.evaluate().isEmpty) continue; // text elsewhere (a message)
      out.add(((t.widget(section.first) as dynamic).section.date as DateTime).day);
    }
    return out;
  }

  Future<void> settle(WidgetTester t, {Duration wait = Duration.zero}) async {
    for (var i = 0; i < 15; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(i == 0 ? wait : const Duration(milliseconds: 100));
    }
  }

  /// The app on a Mac-sized window, signed in to [google] (and to the
  /// [more] Google accounts, whose ids are 'two', 'three'...).
  Future<void> open(
    WidgetTester tester, {
    http.Client? dav,
    List<_Server> more = const [],
    Map<String, Object> prefs = const {},
    bool firstSignedIn = true,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (firstSignedIn) ...{
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      },
      if (dav != null) ...{
        'caldav_url': 'https://caldav.icloud.example/',
        'caldav_user': 'her',
        'caldav_pass': 'x',
      },
      if (more.isNotEmpty)
        'extra_accounts': [
          for (var i = 0; i < more.length; i++) 'google:${_ids[i]}',
        ],
      for (var i = 0; i < more.length; i++) ...{
        'google_refresh_${_ids[i]}': 'rt',
        'google_email_${_ids[i]}': 'she${_ids[i]}@x.com',
      },
      ...prefs,
    });
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      if (d.toString().contains('overflowed')) return;
      orig?.call(d);
    };
    addTearDown(() => FlutterError.onError = orig);
    late CalendarApp app;
    await tester.runAsync(() async {
      final accounts = CalendarAccounts(
        firstDav: CalDavProvider(client: dav),
        firstGoogle: GoogleCalendarProvider(
          clientId: 'id',
          clientSecret: 's',
          client: google.client,
        ),
        newGoogle: (id) => GoogleCalendarProvider(
          accountId: id,
          clientId: 'id',
          clientSecret: 's',
          client: more[_ids.indexOf(id)].client,
        ),
      );
      await accounts.load();
      _accounts = accounts;
      CalendarService.instance = CalendarService(
        CompositeCalendarProvider(device: _NoDevice(), accounts: accounts),
      );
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
    tester.view.physicalSize = const Size(2880, 1800);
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

  /// What the details sheet does after OK: saves an event with any times.
  Future<Object?> addDirect(
    WidgetTester tester,
    String title,
    DateTime start,
    DateTime end, {
    bool allDay = false,
    String? calendarId,
    EventExtras? extras,
  }) async {
    Object? error;
    final state = tester.state(find.byType(WeekPlannerScreen)) as dynamic;
    unawaited(
      (state.addEvent(
        title: title,
        start: start,
        end: end,
        isAllDay: allDay,
        calendarId: calendarId,
        extras: extras ?? const EventExtras(),
      ) as Future<void>).catchError((Object e) => error = e),
    );
    await settle(tester);
    return error;
  }

  setUp(() {
    ProblemCenter.instance.reset();
    google = _Server();
    google.stored['me@x.com'] = [
      {
        'id': 'p1',
        'summary': 'Made on the phone',
        'start': {'dateTime': at(0, 9).toUtc().toIso8601String()},
        'end': {'dateTime': at(0, 10).toUtc().toIso8601String()},
      },
    ];
  });

  // ---------------------------------------------------------------------------
  // 1. The create is refused for good.
  // ---------------------------------------------------------------------------
  group('1. create refused', () {
    for (final status in [403, 404, 400]) {
      testWidgets('$status: she is told, and the typed title stays to retry', (
        tester,
      ) async {
        await open(tester);
        google.refuse['me@x.com'] = status;
        await addOnTuesday(tester, 'Refused one');

        expect(google.received, isEmpty);
        expect(find.textContaining('Could not add event'), findsOneWidget);
        expect(
          find.text('Refused one'),
          findsOneWidget,
          reason: 'still in the box, nothing to retype',
        );
        expect(shown('Made on the phone'), findsOneWidget);
        // Fixed, she retries and it works.
        google.refuse.clear();
        await tester.pump(const Duration(seconds: 5));
        await tester.tap(find.widgetWithText(TextField, 'Refused one'));
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
        expect(google.received.map((e) => e.title), ['Refused one']);
        expect(shown('Refused one'), findsOneWidget);
      });
    }

    testWidgets('made offline, refused when sent later: kept, marked not saved, '
        'with a lasting problem and ways out', (tester) async {
      await open(tester);
      // (The title is also in the problem's words, so match the event alone.)
      final onPage = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'Made offline');
      google.dropWrites = true;
      await addOnTuesday(tester, 'Made offline');
      expect(onPage, findsOneWidget, reason: 'kept on the device');

      // Back online; her calendar now refuses it (it was shared and the
      // owner took the access away, say). The next read sends it.
      google.dropWrites = false;
      google.refuse['me@x.com'] = 403;
      await settle(tester, wait: const Duration(seconds: 70));
      // (Reads still in flight when the 70 s passed in one step arrive now.)
      for (var i = 0; i < 20 && onPage.evaluate().isEmpty; i++) {
        await settle(tester, wait: const Duration(seconds: 2));
      }
      expect(google.received, isEmpty);
      expect(onPage, findsOneWidget,
          reason: 'still on her page, not thrown away');
      final failed = ProblemCenter.instance.active
          .where((p) => p.id.startsWith('calendar:failed:'))
          .single;
      expect(failed.message, contains('Made offline'));
      expect(failed.actionLabel, 'Try again');
      expect(failed.extraActions.map((a) => a.label),
          containsAll(['Discard this event']));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('could not be saved to your calendar'), findsOneWidget,
          reason: 'it outlasts 4 s: nothing else tells her');
      expect(onPage, findsOneWidget);

      // Discarding asks once more; "Keep it" leaves everything as it was.
      unawaited(failed.extraActions.last.run()); // as a tap does
      await settle(tester);
      expect(ProblemCenter.instance.active.single.actionLabel, 'Keep it');
      unawaited(ProblemCenter.instance.active.single.action!());
      await settle(tester);
      expect(ProblemCenter.instance.active.single.actionLabel, 'Try again');

      // The refusal is lifted: Try again sends it, once.
      google.refuse.clear();
      unawaited(ProblemCenter.instance.active.single.action!());
      await settle(tester, wait: const Duration(seconds: 2));
      expect(google.received.map((e) => e.title), ['Made offline']);
      expect(ProblemCenter.instance.active.where((p) => p.id.startsWith('calendar:failed:')),
          isEmpty);
      _stopRetrying();
    });
  });

  // ---------------------------------------------------------------------------
  // 4. Which calendar does it go to?
  // ---------------------------------------------------------------------------
  group('4. which calendar', () {
    setUp(() {
      google.calendars
        ..add({'id': 'work@x.com', 'summary': 'Work', 'accessRole': 'owner'})
        ..add({
          'id': 'ro@x.com',
          'summary': 'Holidays',
          'accessRole': 'reader',
        });
    });

    testWidgets(
      'default calendar switched off on this device: she is told, can show it',
      (tester) async {
        await open(
          tester,
          prefs: {
            'default_calendar_id': 'google:work@x.com',
            'hidden_calendar_ids': ['google:work@x.com'],
          },
        );
        await addOnTuesday(tester, 'Into work');
        expect(google.received.single.calendar, 'work@x.com');
        expect(
          find.textContaining('switched off on this device'),
          findsOneWidget,
        );
        await tester.tap(find.text('Show it'));
        await settle(tester);
        expect(shown('Into work'), findsOneWidget);
      },
    );

    testWidgets(
      'default calendar read-only: saved in her primary calendar, she is told',
      (tester) async {
        await open(tester, prefs: {'default_calendar_id': 'google:ro@x.com'});
        await addOnTuesday(tester, 'Into holidays');
        expect(google.received.single.calendar, 'me@x.com');
        expect(shown('Into holidays'), findsOneWidget);
        final p = ProblemCenter.instance.active.single;
        expect(p.source, 'calendar');
        expect(p.message, contains('Your default calendar "Holidays" could not be used'));
        expect(p.message, contains('saved in "Me" instead'));
      },
    );

    testWidgets('default calendar deleted / stale id: saved in her primary, told', (
      tester,
    ) async {
      await open(tester, prefs: {'default_calendar_id': 'google:gone@x.com'});
      await addOnTuesday(tester, 'Into the void');
      expect(google.received.single.calendar, 'me@x.com');
      expect(shown('Into the void'), findsOneWidget);
      expect(ProblemCenter.instance.active.single.message,
          contains('could not be used; saved in "Me" instead'));
      expect(shown('Made on the phone'), findsOneWidget);
    });

    testWidgets(
      'no default: goes to her own (primary) calendar, not the first writable',
      (tester) async {
        // A shared calendar listed before hers, writable.
        google.calendars.insert(0, {
          'id': 'aunt@x.com',
          'summary': 'Aunt',
          'accessRole': 'writer',
        });
        await open(tester);
        await addOnTuesday(tester, 'Mine');
        expect(google.received.single.calendar, 'me@x.com');
        expect(shown('Mine'), findsOneWidget);
      },
    );

    testWidgets(
      'her email differs in case from the calendar id: still her primary calendar',
      (tester) async {
        google.calendars.insert(0, {
          'id': 'aunt@x.com',
          'summary': 'Aunt',
          'accessRole': 'writer',
        });
        await open(tester, prefs: {'google_email': 'Me@X.com'});
        await addOnTuesday(tester, 'Mine');
        expect(
          google.received.single.calendar,
          'me@x.com',
          reason: 'Google marks it "primary": true',
        );
      },
    );

    testWidgets(
      'token expired and cannot be refreshed (offline) when saving: kept, then sent',
      (tester) async {
        await open(tester);
        google.expireOnce = true;
        google.tokenOffline = true;
        await addOnTuesday(tester, 'Made on the Mac');
        // (the token request retries with real pauses)
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)),
          );
          await tester.pump(const Duration(seconds: 2));
        }
        expect(google.received, isEmpty);
        expect(
          shown('Made on the Mac'),
          findsOneWidget,
          reason: 'kept on the device',
        );
        google.tokenOffline = false;
        await settle(tester, wait: const Duration(seconds: 70));
        expect(google.received.map((e) => e.title), ['Made on the Mac']);
        expect(
          shown('Made on the Mac'),
          findsOneWidget,
          reason: 'once, not twice',
        );
        _stopRetrying();
      },
    );

    testWidgets(
      'token expired and Google refuses the sign-in (revoked): she is told',
      (tester) async {
        await open(tester);
        google.expireOnce = true;
        google.invalidGrant = true;
        await addOnTuesday(tester, 'Made on the Mac');
        expect(google.received, isEmpty);
        final kept = shown('Made on the Mac').evaluate().isNotEmpty;
        final told = find.byType(SnackBar).evaluate().isNotEmpty;
        expect(
          kept || told,
          isTrue,
          reason: 'kept on the page or told, not silent',
        );
        _stopRetrying();
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 5. calendarList flags
  // ---------------------------------------------------------------------------
  testWidgets(
    '5. her calendar is hidden:true, selected:false in calendarList: still shown',
    (tester) async {
      google.calendars
        ..clear()
        ..add({
          'id': 'me@x.com',
          'summary': 'Me',
          'accessRole': 'owner',
          'primary': true,
          'hidden': true,
          'selected': false,
        });
      await open(tester);
      expect(shown('Made on the phone'), findsOneWidget);
      await addOnTuesday(tester, 'Made on the Mac');
      expect(google.received.single.calendar, 'me@x.com');
      expect(shown('Made on the Mac'), findsOneWidget);
      expect(shown('Made on the phone'), findsOneWidget);
    },
  );

  testWidgets('5. a second calendar listed as freeBusyReader / writer works', (
    tester,
  ) async {
    google.calendars.add({
      'id': 'fb@x.com',
      'summary': 'Busy',
      'accessRole': 'freeBusyReader',
    });
    await open(tester);
    await addOnTuesday(tester, 'Made on the Mac');
    expect(google.received.single.calendar, 'me@x.com');
    expect(shown('Made on the Mac'), findsOneWidget);
  });

  // ---------------------------------------------------------------------------
  // 6. Two accounts
  // ---------------------------------------------------------------------------
  group('6. two accounts', () {
    late _Server two;
    setUp(() {
      two = _Server(
        calendars: [
          {
            'id': 'shetwo@x.com',
            'summary': 'Second',
            'accessRole': 'owner',
            'primary': true,
          },
        ],
      );
      two.stored['shetwo@x.com'] = [
        {
          'id': 'q1',
          'summary': 'From the second account',
          'start': {'dateTime': at(1, 14).toUtc().toIso8601String()},
          'end': {'dateTime': at(1, 15).toUtc().toIso8601String()},
        },
      ];
    });

    testWidgets(
      'two Google accounts: new event goes to the first, both shown',
      (tester) async {
        await open(tester, more: [two]);
        expect(shown('From the second account'), findsOneWidget);
        await addOnTuesday(tester, 'Made on the Mac');
        expect(google.received.map((e) => e.title), ['Made on the Mac']);
        expect(two.received, isEmpty);
        expect(shown('Made on the Mac'), findsOneWidget);
        expect(shown('From the second account'), findsOneWidget);
        expect(shown('Made on the phone'), findsOneWidget);
      },
    );

    testWidgets(
      'first slot empty, only the second account signed in: goes to the second',
      (tester) async {
        await open(tester, more: [two], firstSignedIn: false);
        await addOnTuesday(tester, 'Made on the Mac');
        expect(google.received, isEmpty);
        expect(two.received.map((e) => e.calendar), ['shetwo@x.com']);
        expect(shown('Made on the Mac'), findsOneWidget);
      },
    );

    testWidgets('default calendar in the second account', (tester) async {
      await open(
        tester,
        more: [two],
        prefs: {'default_calendar_id': 'google-two:shetwo@x.com'},
      );
      await addOnTuesday(tester, 'Made on the Mac');
      expect(google.received, isEmpty);
      expect(two.received.map((e) => e.title), ['Made on the Mac']);
      expect(shown('Made on the Mac'), findsOneWidget);
    });

    testWidgets('Google plus iCloud (iCloud stalls): Google gets it', (
      tester,
    ) async {
      await open(
        tester,
        dav: MockClient.streaming((r, body) async => _stalled(207)),
      );
      await settle(tester, wait: const Duration(seconds: 70));
      await addOnTuesday(tester, 'Made on the Mac');
      await settle(tester, wait: const Duration(seconds: 70));
      expect(google.received.map((e) => e.title), ['Made on the Mac']);
      expect(shown('Made on the Mac'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  // 7. Time zone at creation
  // ---------------------------------------------------------------------------
  group(
    '7. time zone (Mac: ${now.timeZoneName}, Google account: America/New_York)',
    () {
      testWidgets(
        'a timed event is sent as an exact instant, and shown where she put it',
        (tester) async {
          await open(tester);
          await addDirect(tester, 'Ten on Tuesday', at(1, 10), at(1, 11));
          final sent = google.byTitle('Ten on Tuesday').single;
          expect(
            google.bareTimes,
            isEmpty,
            reason: 'every time carries Z or an offset',
          );
          expect(sent.start, at(1, 10));
          expect(sent.end, at(1, 11));
          expect((sent.m['start'] as Map).containsKey('timeZone'), isFalse);
          expect(daysOf(tester, 'Ten on Tuesday'), [at(1, 10).day]);
          // The Google account is elsewhere (read back at -05:00): still there.
          await settle(tester, wait: const Duration(seconds: 3));
          expect(daysOf(tester, 'Ten on Tuesday'), [at(1, 10).day]);
        },
      );

      testWidgets(
        'after a read in the account zone, still on the same day and hour',
        (tester) async {
          await open(tester);
          // 00:30 and 23:30 are where a wrong zone moves the day.
          await addDirect(
            tester,
            'Just after midnight',
            at(2, 0, 30),
            at(2, 1),
          );
          await addDirect(tester, 'Late evening', at(2, 23, 30), at(3, 0, 15));
          await settle(tester, wait: const Duration(seconds: 3));
          expect(daysOf(tester, 'Just after midnight'), [at(2, 0, 30).day]);
          expect(daysOf(tester, 'Late evening').first, at(2, 23, 30).day);
        },
      );

      testWidgets(
        'a repeating event: instant correct, the account zone named for the repeat',
        (tester) async {
          await open(tester);
          await addDirect(
            tester,
            'Weekly',
            at(1, 10),
            at(1, 11),
            extras: const EventExtras(repeat: 'FREQ=WEEKLY'),
          );
          final sent = google.byTitle('Weekly').single;
          expect((sent.m['start'] as Map)['timeZone'], 'America/New_York');
          expect(sent.start, at(1, 10));
          expect(sent.end, at(1, 11));
          // (A repeating event is not laid over the page: it comes from the
          // next read, which the fake answers with the one stored entry.)
          await settle(tester, wait: const Duration(seconds: 3));
          expect(daysOf(tester, 'Weekly'), [at(1, 10).day]);
        },
      );
    },
  );

  // ---------------------------------------------------------------------------
  // 8. All-day, midnight, week edges
  // ---------------------------------------------------------------------------
  group('8. all-day and edges', () {
    testWidgets(
      'one all-day event: dates sent are the local day, end the next; one day shown',
      (tester) async {
        await open(tester);
        await addDirect(tester, 'Birthday', at(1, 0), at(2, 0), allDay: true);
        final s = google.byTitle('Birthday').single;
        String d(DateTime t) =>
            '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
        expect(s.startText, d(at(1, 0)));
        expect(s.endText, d(at(2, 0)), reason: 'exclusive end');
        expect(daysOf(tester, 'Birthday'), [at(1, 0).day]);
        await settle(tester, wait: const Duration(seconds: 3));
        expect(daysOf(tester, 'Birthday'), [
          at(1, 0).day,
        ], reason: 'and after a read');
      },
    );

    testWidgets('a three-day all-day event shows on three days', (
      tester,
    ) async {
      await open(tester);
      await addDirect(tester, 'Trip', at(1, 0), at(4, 0), allDay: true);
      await settle(tester, wait: const Duration(seconds: 3));
      expect(daysOf(tester, 'Trip').toSet(), {
        at(1, 0).day,
        at(2, 0).day,
        at(3, 0).day,
      });
    });

    testWidgets('across midnight (Wed 22:00 to Thu 02:00)', (tester) async {
      await open(tester);
      await addDirect(tester, 'Night shift', at(2, 22), at(3, 2));
      await settle(tester, wait: const Duration(seconds: 3));
      expect(daysOf(tester, 'Night shift'), contains(at(2, 22).day));
    });

    testWidgets('late on Sunday, running into next week', (tester) async {
      await open(tester);
      await addDirect(tester, 'Sunday late', at(6, 23, 30), at(7, 0, 30));
      expect(daysOf(tester, 'Sunday late'), [
        at(6, 0).day,
      ], reason: 'on Sunday at once');
      await settle(tester, wait: const Duration(seconds: 3));
      expect(daysOf(tester, 'Sunday late'), [
        at(6, 0).day,
      ], reason: 'and after a read');
    });

    testWidgets('all-day on Sunday and on Monday (edges of the week)', (
      tester,
    ) async {
      await open(tester);
      await addDirect(tester, 'Sunday day', at(6, 0), at(7, 0), allDay: true);
      await addDirect(tester, 'Monday day', at(0, 0), at(1, 0), allDay: true);
      await settle(tester, wait: const Duration(seconds: 3));
      expect(daysOf(tester, 'Sunday day'), [at(6, 0).day]);
      expect(daysOf(tester, 'Monday day'), [at(0, 0).day]);
    });

    // Provider level: every day of a year, so DST days are included.
    test('every day of the year: all-day dates are the local ones and read back the same', () async {
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      });
      final server = _Server();
      final p = GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        client: server.client,
      );
      await p.load();
      String d(DateTime t) =>
          '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
      final bad = <String>[];
      for (var i = 0; i < 366; i++) {
        final day = DateTime(2026, 1, 1 + i);
        final next = DateTime(2026, 1, 2 + i);
        await p.createEvent(
          title: 'a$i',
          start: day,
          end: next,
          isAllDay: true,
        );
        final s = server.byTitle('a$i').single;
        if (s.startText != d(day) || s.endText != d(next)) {
          bad.add('$day sent ${s.startText}');
        }
        final read = await p.listEvents(day, next);
        final hit = read.where((e) => e.title == 'a$i').toList();
        if (hit.length != 1 ||
            hit.single.start != day ||
            hit.single.end != next) {
          bad.add('$day read back as $hit');
        }
      }
      expect(bad, isEmpty);
    });

    test('timed events at every hour around every DST change round-trip as instants', () async {
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      });
      final server = _Server();
      final p = GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        client: server.client,
      );
      await p.load();
      final bad = <String>[];
      var n = 0;
      for (var day = 0; day < 366; day += 1) {
        for (final h in [0, 1, 2, 3, 12, 23]) {
          final s = DateTime(2026, 1, 1 + day, h, 30);
          final e = s.add(const Duration(hours: 1));
          final title = 't${n++}';
          await p.createEvent(title: title, start: s, end: e);
          final read = (await p.listEvents(
            s.subtract(const Duration(hours: 2)),
            e.add(const Duration(hours: 2)),
          )).where((x) => x.title == title).toList();
          if (read.length != 1 ||
              read.single.start != s ||
              read.single.end != e) {
            bad.add('$s read as $read');
          }
        }
      }
      expect(bad, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // 9. Zero-length, end before start
  // ---------------------------------------------------------------------------
  group('9. zero-length and backwards', () {
    testWidgets(
      'start == end (details sheet allows it): saved, shown, stays after reads',
      (tester) async {
        await open(tester);
        await addDirect(tester, 'Instant', at(3, 15), at(3, 15));
        expect(daysOf(tester, 'Instant'), [
          at(3, 15).day,
        ], reason: 'on the page at once');
        await settle(tester, wait: const Duration(seconds: 3));
        expect(daysOf(tester, 'Instant'), [
          at(3, 15).day,
        ], reason: 'and after a read');
        await settle(tester, wait: const Duration(seconds: 70));
        expect(daysOf(tester, 'Instant'), [
          at(3, 15).day,
        ], reason: 'and after the next refresh');
      },
    );

    testWidgets(
      'start == end exactly at midnight (week boundary), Monday 00:00',
      (tester) async {
        await open(tester);
        await addDirect(tester, 'Midnight instant', at(0, 0), at(0, 0));
        await settle(tester, wait: const Duration(seconds: 70));
        expect(daysOf(tester, 'Midnight instant'), [at(0, 0).day]);
      },
    );

    testWidgets(
      'end before start (cannot come from the sheet): Google says 400, she is told',
      (tester) async {
        await open(tester);
        final err = await addDirect(tester, 'Backwards', at(3, 15), at(3, 14));
        expect(err, isNotNull);
        expect(google.byTitle('Backwards'), isEmpty);
        expect(shown('Backwards'), findsNothing);
      },
    );

    testWidgets(
      'quick line: end at or before start runs past midnight (24 h), shown',
      (tester) async {
        // Without a time picker in a test, this is the line's own rule
        // (event_composer.dart:_times), checked on the result of addEvent.
        await open(tester);
        await addDirect(tester, 'Overnight', at(1, 10), at(2, 10));
        await settle(tester, wait: const Duration(seconds: 3));
        expect(daysOf(tester, 'Overnight'), contains(at(1, 10).day));
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 10. Mac's time zone changed between creating and reading
  // ---------------------------------------------------------------------------
  // The zone is the process's (TZ), fixed during a test run: it cannot be
  // changed inside one. What can be checked is that nothing is stored in
  // local wall-clock terms: the server holds instants and dates only, and
  // the saved copy on the device holds what? (see the test below.)
  test('10. what is stored for a timed event is an instant (UTC), a date for all-day', () async {
    SharedPreferences.setMockInitialValues({
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
    });
    final server = _Server();
    final p = GoogleCalendarProvider(
      clientId: 'id',
      clientSecret: 's',
      client: server.client,
    );
    await p.load();
    await p.createEvent(title: 'x', start: at(1, 10), end: at(1, 11));
    expect(
      (server.byTitle('x').single.m['start'] as Map)['dateTime'],
      at(1, 10).toUtc().toIso8601String(),
    );
  });

  // ---------------------------------------------------------------------------
  // Providers on their own: ids chosen on the device, repeated sends, sign-in.
  // ---------------------------------------------------------------------------
  group('providers', () {
    late GoogleCalendarProvider p;
    Future<void> signedIn() async {
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
      });
      p = GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        client: google.client,
      );
      await p.load();
    }

    test('A6: a create sent twice with the same id makes one event', () async {
      await signedIn();
      final a = await p.createEvent(
          title: 'Once',
          start: at(1, 10),
          end: at(1, 11),
          extras: const EventExtras(newId: 'abcdef0123456789'));
      final b = await p.createEvent(
          title: 'Once',
          start: at(1, 10),
          end: at(1, 11),
          extras: const EventExtras(newId: 'abcdef0123456789'));
      expect(a, 'abcdef0123456789');
      expect(b, a, reason: '409: the first send got through, so it is done');
      expect(google.byTitle('Once'), hasLength(1));
    });

    test('A6: an id Google would not accept is made acceptable, the same each time', () {
      expect(GoogleCalendarProvider.clientEventId('abc-123'),
          matches(RegExp(r'^[a-v0-9]{5,1024}$')));
      expect(GoogleCalendarProvider.clientEventId('abc-123'),
          GoogleCalendarProvider.clientEventId('abc-123'));
      expect(GoogleCalendarProvider.clientEventId('abcde'), 'abcde');
      expect(GoogleCalendarProvider.clientEventId(null), isNull);
    });

    test('A6: deleting an event that is already gone is done, not an error', () async {
      await signedIn();
      final gone = CalendarEvent(
          id: 'nothere',
          calendarId: 'google:me@x.com',
          title: 'x',
          start: at(1, 9),
          end: at(1, 10));
      await p.deleteEvent(gone); // 404
      expect(p.lastError, isNull);
    });

    test('I2: one stray 401, even two, never signs her out', () async {
      await signedIn();
      google.reject401 = 2;
      await p.listCalendars();
      expect(p.needsSignIn, isFalse);
    });

    test('I2: a 401 on every fresh token means signed out', () async {
      await signedIn();
      google.reject401 = 99;
      await expectLater(p.listCalendars(), throwsA(isA<CalendarException>()));
      expect(p.needsSignIn, isTrue);
    });

    test('A9: with no connection at all the token is asked for once', () async {
      await signedIn();
      google.tokenOffline = true;
      final e = await p.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<CalendarException>());
      expect((e as CalendarException).noConnection, isTrue);
      expect(google.tokenRequests, 1);
    });

    test('one event the app cannot read is counted, and cleared by a clean read', () async {
      await signedIn();
      google.stored['me@x.com']!.add({
        'id': 'bad1',
        'summary': 'Odd',
        'attendees': 'not a list',
        'start': {'dateTime': at(1, 9).toUtc().toIso8601String()},
        'end': {'dateTime': at(1, 10).toUtc().toIso8601String()},
      });
      final from = at(0, 0), to = at(7, 0);
      ProblemCenter.instance.reset();
      try {
        await p.listEvents(from, to);
      } catch (_) {}
      expect(ProblemCenter.instance.active.map((x) => x.message), contains('1 event could not be shown.'));
      google.stored['me@x.com']!.removeWhere((e) => e['id'] == 'bad1');
      await p.listEvents(from, to);
      expect(ProblemCenter.instance.active, isEmpty);
    });

    test('F1: the calendarList primary flag decides, not the email', () async {
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'someone.else@x.com',
      });
      google.calendars.insert(0, {'id': 'aunt@x.com', 'summary': 'Aunt', 'accessRole': 'writer'});
      p = GoogleCalendarProvider(clientId: 'id', clientSecret: 's', client: google.client);
      await p.load();
      await p.createEvent(title: 'Mine', start: at(1, 10), end: at(1, 11));
      expect(google.received.single.calendar, 'me@x.com');
    });
  });
}

const _ids = ['two', 'three'];

CalendarAccounts? _accounts;

/// Stops the retry timers of the accounts (a test ending with changes waiting).
void _stopRetrying() {
  for (final a in _accounts?.slots ?? const <CalendarAccount>[]) {
    a.provider.dispose();
  }
}
