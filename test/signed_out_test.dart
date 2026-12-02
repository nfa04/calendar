// Signed out of an account, end to end through the real app: Google refuses
// the saved sign-in (or it is lost, damaged, or calendar access was not
// allowed), or a CalDAV server refuses the saved password. She must be
// told at once, which account and why, on every screen, until she signs in
// again or removes the account; her saved events stay; what she adds
// meanwhile waits and is sent after she signs in again. Real Google and
// CalDAV code; only the network (and, for the phone, the sign-in plugin) is
// simulated. Helpers are copied from mac_missing_events_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/ical.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/signed_out_banner.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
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

const _calendarScope = 'https://www.googleapis.com/auth/calendar';

/// Google Calendar with her own calendar, holding what was added to it.
class _Google {
  final events = <Map<String, Object?>>[];
  final inserted = <String>[];

  /// What Google answers when the saved sign-in is renewed: null for
  /// success, else the error description of the refusal.
  String? refuse;
  int refuseStatus = 400;
  String refuseError = 'invalid_grant';

  /// The next calendar request is answered 401 (the access token ran out
  /// early), so the app asks for a new one.
  bool expireToken = false;

  /// Every calendar request is answered like this (status, reason), e.g.
  /// 403 with `insufficientPermissions`, until it is set to null.
  (int, String)? apiError;

  /// What a new sign-in is granted (she can untick the calendar).
  String grantedScope = 'openid email $_calendarScope';

  var tokenRequests = 0;

  static String _idToken() {
    final payload = base64Url.encode(utf8.encode(jsonEncode({'email': 'me@x.com'})));
    return 'h.${payload.replaceAll('=', '')}.s';
  }

  late final client = MockClient.streaming((r, body) async {
    final text = await body.bytesToString();
    http.StreamedResponse json(Object o, [int status = 200]) => http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(o))), status,
        headers: {'content-type': 'application/json'});
    if (r.url.host == 'oauth2.googleapis.com') {
      tokenRequests++;
      final grant = Uri.splitQueryString(text)['grant_type'];
      if (grant == 'refresh_token' && refuse != null) {
        return json({'error': refuseError, 'error_description': refuse}, refuseStatus);
      }
      return json({
        'access_token': 'at',
        'expires_in': 3600,
        if (grant == 'authorization_code') ...{
          'refresh_token': 'rt2',
          'id_token': _idToken(),
          'scope': grantedScope,
        },
      });
    }
    if (expireToken) {
      expireToken = false;
      return json({'error': {'code': 401, 'message': 'Invalid Credentials'}}, 401);
    }
    if (apiError case (final status, final reason)?) {
      // Both of Google's error formats.
      return json({
        'error': {
          'code': status,
          'message': 'The request failed',
          'errors': [
            {'reason': reason, 'domain': 'global'},
          ],
          'details': [
            {'@type': 'type.googleapis.com/google.rpc.ErrorInfo', 'reason': reason},
          ],
        },
      }, status);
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
    if (path.endsWith('/events') && r.method == 'GET') return json({'items': events});
    return json({});
  });
}

/// An iCloud-like CalDAV server with one calendar and one event.
class _Dav {
  _Dav(DateTime monday) {
    add('Dentist', monday.add(const Duration(hours: 11)));
  }

  /// The server no longer accepts the password.
  bool reject = false;
  final calls = <String>[];
  final puts = <String>[];
  final _events = <String>[];
  // Where an event was written, when the app chose the address (PUT).
  final _hrefs = <int, String>{};

  void add(String title, DateTime start) {
    _events.add('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n'
        'UID:${_events.length}@x\r\nDTSTART:${formatUtc(start)}\r\n'
        'DTEND:${formatUtc(start.add(const Duration(hours: 1)))}\r\n'
        'SUMMARY:$title\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n');
  }

  late final client = MockClient.streaming((r, body) async {
    final text = await body.bytesToString();
    calls.add('${r.method} ${r.url.path}');
    http.StreamedResponse res(int status, [String body = '']) => http.StreamedResponse(
        Stream.value(utf8.encode(body)), status,
        headers: {'content-type': 'application/xml'});
    if (reject) return res(401);
    switch (r.method) {
      case 'PROPFIND':
        return res(207, '''<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
<d:response><d:href>/cal/</d:href><d:propstat><d:prop><d:displayname>Home</d:displayname>
<d:resourcetype><d:collection/><c:calendar/></d:resourcetype>
<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>
</d:prop></d:propstat></d:response></d:multistatus>''');
      case 'REPORT':
        return res(207, '''<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
${[
          for (var i = 0; i < _events.length; i++)
            '<d:response><d:href>${_hrefs[i] ?? '/cal/e$i.ics'}</d:href><d:propstat><d:prop><c:calendar-data>${_events[i]}</c:calendar-data></d:prop></d:propstat></d:response>',
        ].join()}
</d:multistatus>''');
      case 'PUT':
        final title = RegExp(r'SUMMARY:(.*)').firstMatch(text)!.group(1)!.trim();
        puts.add(title);
        _hrefs[_events.length] = r.url.path;
        _events.add(text);
        return res(201);
    }
    return res(200);
  });
}

/// The sign-in plugin of phones, answering as if she signed in.
class _FakeAppAuth implements FlutterAppAuth {
  _FakeAppAuth(this.google);
  final _Google google;
  final requests = <AuthorizationTokenRequest>[];

  @override
  Future<AuthorizationTokenResponse> authorizeAndExchangeCode(
      AuthorizationTokenRequest request) async {
    requests.add(request);
    return AuthorizationTokenResponse(
        'at',
        'rt3',
        DateTime.now().add(const Duration(hours: 1)),
        _Google._idToken(),
        'Bearer',
        google.grantedScope.split(' '),
        null,
        null);
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  late _Google google;
  PlannerStore? store;
  CalendarAccounts? current;
  final authUrls = <Uri>[];

  // The notice, as it reads for the usual case: Google ended the sign-in.
  final ended = find.textContaining('Google ended the sign-in for me@x.com.');
  // Every account's part of the notice ends with this.
  final kept = find.textContaining('Your events are kept on this device');
  const reasonRevoked =
      'This happens after a password change, when access is removed in the Google account, or after a long time unused.';

  Finder shown(String title) => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(title));

  Future<void> settle(WidgetTester t, {Duration wait = Duration.zero, int rounds = 15}) async {
    for (var i = 0; i < rounds; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(i == 0 ? wait : const Duration(milliseconds: 100));
    }
  }

  /// The app on a Mac-sized window (or [size], in logical pixels). With
  /// [restart] it is started again: the same database and saved settings,
  /// new providers. A null in [prefs] removes that saved value.
  Future<void> open(WidgetTester tester,
      {http.Client? dav,
      Map<String, Object?> prefs = const {},
      Size size = const Size(1440, 900),
      bool restart = false}) async {
    if (!restart) {
      store = null;
      SharedPreferences.setMockInitialValues({
        'google_refresh': 'rt',
        'google_email': 'me@x.com',
        if (dav != null) ...{
          'caldav_url': 'https://caldav.icloud.example/cal',
          'caldav_user': 'her',
          'caldav_pass': 'x',
        },
        for (final e in prefs.entries)
          if (e.value != null) e.key: e.value!,
      });
      final p = await SharedPreferences.getInstance();
      for (final e in prefs.entries) {
        if (e.value == null) await p.remove(e.key);
      }
    } else {
      await tester.pumpWidget(const SizedBox());
      // The app closed: its timers go with it.
      for (final a in current!.slots) {
        a.provider.dispose();
      }
    }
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
          clientId: 'id',
          clientSecret: 's',
          client: google.client,
          // Her browser, answering at once: Google sends it back to the
          // app's loopback address with a code.
          openBrowser: (url) async {
            authUrls.add(url);
            final redirect = Uri.parse(url.queryParameters['redirect_uri']!);
            final state = url.queryParameters['state'];
            final s = await Socket.connect('127.0.0.1', redirect.port);
            s.write('GET /?code=c&state=$state HTTP/1.1\r\nHost: x\r\n'
                'Connection: close\r\n\r\n');
            unawaited(s.drain<void>().then((_) => s.close(), onError: (_) {}));
          },
        ),
      );
      await accounts.load();
      current = accounts;
      CalendarService.instance = CalendarService(
          CompositeCalendarProvider(device: _NoDevice(), accounts: accounts));
      store ??= await PlannerStore.open(path: inMemoryDatabasePath);
      CalendarOutbox.instance.attach(store!);
      final notes = Notes(store!, await store!.loadNotes());
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store!);
      app = CalendarApp(store: store!, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = size * 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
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

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await settle(tester, wait: const Duration(seconds: 1));
  }

  /// The notice stays over swipes to other weeks and back, without a
  /// button to close it.
  Future<void> expectNoticeAcrossSwipes(WidgetTester tester, {int swipes = 2}) async {
    expect(kept, findsOneWidget);
    for (var i = 0; i < swipes; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(kept, findsOneWidget, reason: 'not dismissed by swipe ${i + 1}');
    }
    for (var i = 0; i < swipes; i++) {
      await key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(kept, findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(
        find.descendant(of: find.byType(SignedOutBanner), matching: find.byIcon(Icons.close)),
        findsNothing,
        reason: 'nothing to close it with');
  }

  /// Taps the notice's button and waits for the sign-in through the
  /// (simulated) browser to finish.
  Future<void> signInAgain(WidgetTester tester) async {
    await tester.tap(find.text('Sign in').first);
    for (var i = 0; i < 20 && kept.evaluate().isNotEmpty; i++) {
      await settle(tester, rounds: 5);
    }
    await settle(tester);
  }

  Future<void> openMenuItem(WidgetTester tester, String item) async {
    await tester.tap(find.byTooltip('Menu'));
    await settle(tester, wait: const Duration(seconds: 1));
    await tester.tap(find.widgetWithText(ListTile, item));
    await settle(tester, wait: const Duration(seconds: 1));
  }

  /// Settings, scrolled to the accounts.
  Future<void> openSettings(WidgetTester tester) async {
    await openMenuItem(tester, 'Settings');
    await tester.dragUntilVisible(
        find.text('ACCOUNTS'), find.byType(ListView).last, const Offset(0, -300));
    await settle(tester);
  }

  /// Closes the app at the end of a test, so no timer of a waiting change
  /// is left running.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    for (final a in current!.slots) {
      a.provider.dispose();
    }
  }

  /// Google refuses the saved sign-in at the next read of the calendar.
  void googleRefusesNow() {
    google.refuse = 'Token has been expired or revoked.';
    google.expireToken = true;
  }

  Future<void> refusedBySwipe(WidgetTester tester) async {
    googleRefusesNow();
    await key(tester, LogicalKeyboardKey.arrowRight); // the next read finds out
    await key(tester, LogicalKeyboardKey.arrowLeft);
  }

  setUp(() {
    authUrls.clear();
    google = _Google()
      ..events.add({
        'id': 'p1',
        'summary': 'Made on the phone',
        'start': {'dateTime': monday.add(const Duration(hours: 9)).toUtc().toIso8601String()},
        'end': {'dateTime': monday.add(const Duration(hours: 10)).toUtc().toIso8601String()},
      });
  });

  testWidgets('refused in the middle of a session: told, events stay, new ones wait',
      (tester) async {
    await open(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'worked at first');
    expect(kept, findsNothing);

    await refusedBySwipe(tester);

    await expectNoticeAcrossSwipes(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'saved events stay');

    await addOnTuesday(tester, 'Made while signed out');
    expect(google.inserted, isEmpty, reason: 'nothing can be sent yet');
    expect(shown('Made while signed out'), findsOneWidget, reason: 'she still sees it');
    expect(CalendarOutbox.instance.queued.value, greaterThan(0));

    google.refuse = null;
    await signInAgain(tester);
    expect(kept, findsNothing, reason: 'gone once she signs in');
    expect(google.inserted, ['Made while signed out'], reason: 'sent, once');
    expect(shown('Made while signed out'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
    final p = await SharedPreferences.getInstance();
    expect(p.getString('google_refresh'), 'rt2', reason: 'the new sign-in is kept');
    expect(p.getString('google_signout_reason'), isNull);
    expect(authUrls.single.queryParameters['prompt'], contains('consent'),
        reason: 'the permissions are asked for again');
  });

  testWidgets('a refusal found by the reminders reading in the background shows at once',
      (tester) async {
    await open(tester);
    expect(kept, findsNothing);

    // No swipe, no reload: only what the reminders do, straight to the
    // account (CalendarAccounts.set is what they walk through).
    googleRefusesNow();
    final account = current!.slots.firstWhere((a) => a.google != null);
    await tester.runAsync(() async {
      try {
        await account.provider.inner.listEvents(monday, monday.add(const Duration(days: 7)));
      } catch (_) {}
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(ended, findsOneWidget, reason: 'told without anyone looking at the week');
    expect(find.text('Sign in'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'the week is untouched');
  });

  testWidgets('a refusal found by adding an event shows at once', (tester) async {
    await open(tester);
    googleRefusesNow();
    await addOnTuesday(tester, 'Made just now');
    expect(ended, findsOneWidget, reason: 'told right away, no swipe');
    expect(google.inserted, isEmpty);
    expect(shown('Made just now'), findsOneWidget, reason: 'it is not lost');
    expect(CalendarOutbox.instance.queued.value, greaterThan(0));
    google.refuse = null;
    await signInAgain(tester);
    expect(google.inserted, ['Made just now']);
  });

  testWidgets('the notice says which account and why', (tester) async {
    await open(tester);
    await refusedBySwipe(tester);
    expect(
        find.text('Google ended the sign-in for me@x.com. $reasonRevoked '
            'Your events are kept on this device; new ones will be sent once you sign in.'),
        findsOneWidget);
  });

  testWidgets('the notice stays: 10 swipes, other views, Settings, a restart', (tester) async {
    await open(tester);
    await refusedBySwipe(tester);
    await expectNoticeAcrossSwipes(tester, swipes: 10);

    for (final view in ['Month', 'Year', 'Notes', 'Week']) {
      await openMenuItem(tester, view);
      expect(kept, findsOneWidget, reason: 'still there in $view');
      expect(find.text('Sign in'), findsOneWidget, reason: 'with its button in $view');
    }

    await openSettings(tester);
    expect(kept, findsOneWidget, reason: 'on Settings too, however far it is scrolled');
    expect(find.text('Sign in again'), findsOneWidget);
    await tester.pageBack();
    await settle(tester, wait: const Duration(seconds: 1));
    expect(kept, findsOneWidget);

    await open(tester, restart: true);
    expect(kept, findsOneWidget, reason: 'and after a restart');
    expect(ended, findsOneWidget, reason: 'with the same words');
    await expectNoticeAcrossSwipes(tester, swipes: 10);
    await openMenuItem(tester, 'Month');
    expect(kept, findsOneWidget);
  });

  testWidgets('refused on a fresh start, and again after another restart', (tester) async {
    await open(tester);
    expect(shown('Made on the phone'), findsOneWidget, reason: 'worked at first');
    await settle(tester); // let the saved copy reach the database

    // The app is closed; Google no longer accepts the saved sign-in.
    google.refuse = 'Token has been expired or revoked.';
    await open(tester, restart: true);
    await settle(tester, wait: const Duration(seconds: 70));
    expect(kept, findsOneWidget, reason: 'told on a fresh start');
    expect(shown('Made on the phone'), findsOneWidget, reason: 'saved events stay');
    await expectNoticeAcrossSwipes(tester);

    // Closed and opened once more (Google is not even asked now).
    final asked = google.tokenRequests;
    await open(tester, restart: true);
    expect(kept, findsOneWidget, reason: 'it comes back after a restart');
    expect(shown('Made on the phone'), findsOneWidget);
    expect(google.tokenRequests, asked, reason: 'no sign-in left to try');

    await addOnTuesday(tester, 'Made while signed out');
    // Another restart: the waiting event is still waiting (saved on disk).
    await open(tester, restart: true);
    expect(shown('Made while signed out'), findsOneWidget);
    expect(google.inserted, isEmpty);

    google.refuse = null;
    await signInAgain(tester);
    expect(kept, findsNothing);
    expect(google.inserted, ['Made while signed out']);
    expect(shown('Made while signed out'), findsOneWidget);
    expect(shown('Made on the phone'), findsOneWidget);
  });

  testWidgets('another account does not take the events of a signed-out one', (tester) async {
    final davCalls = <String>[];
    final dav = MockClient.streaming((r, body) async {
      davCalls.add('${r.method} ${r.url.path}');
      return http.StreamedResponse(const Stream.empty(), 500);
    });
    await open(tester, dav: dav);
    await refusedBySwipe(tester);
    expect(kept, findsOneWidget);

    davCalls.clear();
    await addOnTuesday(tester, 'Made while signed out');
    expect(davCalls.where((c) => c.startsWith('PUT')), isEmpty,
        reason: 'not silently sent to the other calendar');
    expect(shown('Made while signed out'), findsOneWidget);

    google.refuse = null;
    await signInAgain(tester);
    expect(google.inserted, ['Made while signed out'], reason: 'it reaches her Google calendar');
    expect(davCalls.where((c) => c.startsWith('PUT')), isEmpty);
  });

  group('other ways of losing the sign-in say so, not an empty week', () {
    for (final (name, prefs) in <(String, Map<String, Object?>)>[
      ('the saved sign-in is missing after an update', {'google_refresh': null}),
      ('the saved sign-in is empty', {'google_refresh': ''}),
      ('the saved sign-in is damaged (not text)', {'google_refresh': 42}),
    ]) {
      testWidgets(name, (tester) async {
        await open(tester, prefs: prefs);
        expect(ended, findsOneWidget);
        expect(find.text('Sign in'), findsOneWidget);
        await key(tester, LogicalKeyboardKey.arrowRight);
        expect(kept, findsOneWidget);
        await key(tester, LogicalKeyboardKey.arrowLeft);

        await signInAgain(tester);
        expect(kept, findsNothing);
        expect(shown('Made on the phone'), findsOneWidget, reason: 'the week is back');
      });
    }

    testWidgets('a damaged email does not stop the app starting', (tester) async {
      await open(tester, prefs: {'google_email': 7});
      expect(shown('Made on the phone'), findsOneWidget);
    });

    testWidgets('Settings offers to sign in again', (tester) async {
      await open(tester, prefs: {'google_refresh': null});
      await openSettings(tester);
      expect(find.text('me@x.com'), findsOneWidget, reason: 'the account is still listed');
      expect(find.text('Sign in again'), findsOneWidget);
    });
  });

  group('removing the account is the other way out', () {
    testWidgets('signing out herself in Settings forgets the account, with no notice',
        (tester) async {
      await open(tester);
      await openSettings(tester);
      await tester.tap(find.byTooltip('Sign out'));
      await settle(tester, wait: const Duration(seconds: 1));
      expect(find.byTooltip('Sign out'), findsNothing, reason: 'the account is gone');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('google_email'), isNull);
      expect(p.getString('google_refresh'), isNull);
      await tester.pageBack();
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing);
    });

    testWidgets('removing a signed-out account takes the notice away, also in Settings',
        (tester) async {
      await open(tester);
      await refusedBySwipe(tester);
      expect(kept, findsOneWidget);
      await openSettings(tester);
      expect(kept, findsOneWidget);
      await tester.tap(find.byTooltip('Sign out'));
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing, reason: 'gone at once, on Settings itself');
      await tester.pageBack();
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing);
      await open(tester, restart: true);
      expect(kept, findsNothing, reason: 'and it does not come back');
    });
  });

  group('Google refuses in other ways, or the calendar was not allowed', () {
    testWidgets('any other refusal of the renewal means signed out, with its own words',
        (tester) async {
      await open(tester);
      google
        ..refuseStatus = 401
        ..refuseError = 'invalid_client';
      await refusedBySwipe(tester);
      expect(
          find.textContaining('Google refused the saved sign-in for me@x.com.'),
          findsOneWidget);
      await expectNoticeAcrossSwipes(tester);
      await addOnTuesday(tester, 'Made while signed out');
      expect(google.inserted, isEmpty);
      expect(CalendarOutbox.instance.queued.value, greaterThan(0), reason: 'waits, not fails');
      // The words survive a restart.
      await open(tester, restart: true);
      expect(find.textContaining('Google refused the saved sign-in for me@x.com.'),
          findsOneWidget);
      await finish(tester);
    });

    testWidgets('Google being busy is not a sign-out', (tester) async {
      await open(tester);
      google
        ..refuseStatus = 503
        ..refuseError = 'backendError';
      await refusedBySwipe(tester);
      expect(kept, findsNothing);
      expect(shown('Made on the phone'), findsOneWidget);
      await addOnTuesday(tester, 'Made while busy');
      expect(kept, findsNothing);
      expect(CalendarOutbox.instance.queued.value, greaterThan(0));
      google.refuse = null;
      await finish(tester);
    });

    for (final reason in ['insufficientPermissions', 'ACCESS_TOKEN_SCOPE_INSUFFICIENT']) {
      testWidgets('calendar access not allowed ($reason): says so, shows at once',
          (tester) async {
        await open(tester);
        google.apiError = (403, reason);
        await addOnTuesday(tester, 'Made just now');
        const words = "Calendar access wasn't allowed for me@x.com. "
            "Sign in again and tick 'See and edit your calendars'.";
        expect(find.textContaining(words), findsOneWidget);
        expect(find.text('Sign in'), findsOneWidget);
        expect(shown('Made just now'), findsOneWidget);
        expect(CalendarOutbox.instance.queued.value, greaterThan(0));
        await expectNoticeAcrossSwipes(tester);

        await open(tester, restart: true);
        expect(find.textContaining(words), findsOneWidget, reason: 'after a restart too');

        // She signs in again and allows it this time.
        google.apiError = null;
        await signInAgain(tester);
        expect(kept, findsNothing);
        expect(google.inserted, ['Made just now']);
      });
    }

    testWidgets('a 403 about too many requests is only waiting', (tester) async {
      await open(tester);
      for (final reason in ['rateLimitExceeded', 'userRateLimitExceeded', 'quotaExceeded']) {
        google.apiError = (403, reason);
        await addOnTuesday(tester, 'Made during $reason');
        expect(kept, findsNothing, reason: reason);
        expect(find.textContaining("wasn't allowed"), findsNothing, reason: reason);
      }
      expect(CalendarOutbox.instance.queued.value, greaterThan(0), reason: 'kept to send later');
      google.apiError = null;
      await finish(tester);
    });

    testWidgets('a calendar she may not change is not a sign-out', (tester) async {
      await open(tester);
      google.apiError = (403, 'forbiddenForNonOrganizer');
      await addOnTuesday(tester, 'Not allowed here');
      expect(kept, findsNothing);
      google.apiError = null;
      await finish(tester);
    });

    testWidgets('signing in again without ticking the calendar says so at once',
        (tester) async {
      await open(tester, prefs: {'google_refresh': null});
      expect(ended, findsOneWidget);
      google.grantedScope = 'openid email';
      await tester.tap(find.text('Sign in'));
      for (var i = 0; i < 10; i++) {
        await settle(tester, rounds: 5);
      }
      expect(find.textContaining("Calendar access wasn't allowed for me@x.com."),
          findsWidgets,
          reason: 'in the message and in the notice');
      expect(kept, findsOneWidget, reason: 'still signed out');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('google_refresh'), isNull, reason: 'no useless sign-in kept');

      google.grantedScope = 'openid email $_calendarScope';
      await signInAgain(tester);
      expect(kept, findsNothing);
    });
  });

  group('the phone (iPad, iPhone, Android)', () {
    for (final platform in ['ios', 'android']) {
      group(platform, () {
        late _FakeAppAuth auth;
        setUp(() {
          GoogleCalendarProvider.phoneOverride = platform;
          auth = _FakeAppAuth(google);
          GoogleCalendarProvider.appAuth = () => auth;
        });
        tearDown(() {
          GoogleCalendarProvider.phoneOverride = null;
          GoogleCalendarProvider.appAuth = FlutterAppAuth.new;
        });

        testWidgets('refused: told, and Sign in goes through the phone sign-in',
            (tester) async {
          await open(tester);
          expect(shown('Made on the phone'), findsOneWidget);
          await refusedBySwipe(tester);
          expect(ended, findsOneWidget);
          expect(shown('Made on the phone'), findsOneWidget);
          await addOnTuesday(tester, 'Made while signed out');
          expect(google.inserted, isEmpty);

          google.refuse = null;
          await tester.tap(find.text('Sign in'));
          for (var i = 0; i < 10 && kept.evaluate().isNotEmpty; i++) {
            await settle(tester, rounds: 5);
          }
          await settle(tester);
          expect(auth.requests, hasLength(1), reason: 'the phone sign-in was used');
          expect(authUrls, isEmpty, reason: 'not the desktop browser');
          final r = auth.requests.single;
          expect(r.scopes, contains(_calendarScope));
          expect(r.redirectUrl,
              platform == 'ios' ? 'com.googleusercontent.apps.id:/oauth2redirect' : 'org.nfa04.calendar:/oauth2redirect');
          expect(r.promptValues, contains('consent'));
          expect(kept, findsNothing);
          expect(google.inserted, ['Made while signed out']);
          final p = await SharedPreferences.getInstance();
          expect(p.getString('google_refresh'), 'rt3');
        });

        testWidgets('calendar not ticked on the phone: says so at once', (tester) async {
          await open(tester, prefs: {'google_refresh': null});
          expect(ended, findsOneWidget);
          google.grantedScope = 'openid email';
          await tester.tap(find.text('Sign in'));
          for (var i = 0; i < 10; i++) {
            await settle(tester, rounds: 5);
          }
          expect(auth.requests, hasLength(1));
          expect(find.textContaining("Calendar access wasn't allowed for me@x.com."),
              findsWidgets);
          expect(kept, findsOneWidget);
          final p = await SharedPreferences.getInstance();
          expect(p.getString('google_refresh'), isNull);
        });

        testWidgets('the calendar permission taken away later (403)', (tester) async {
          await open(tester);
          google.apiError = (403, 'insufficientPermissions');
          await key(tester, LogicalKeyboardKey.arrowRight);
          await key(tester, LogicalKeyboardKey.arrowLeft);
          expect(find.textContaining("Calendar access wasn't allowed for me@x.com."),
              findsOneWidget);
          await finish(tester);
        });
      });
    }
  });

  group('CalDAV / iCloud', () {
    late _Dav dav;
    const noGoogle = <String, Object?>{'google_refresh': null, 'google_email': null};
    final refusedText = find.textContaining('iCloud refused the password for her.');

    setUp(() => dav = _Dav(monday));

    Future<void> refusedByServer(WidgetTester tester) async {
      dav.reject = true;
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowLeft);
    }

    testWidgets('the server refuses the password: told, events stay, new ones wait, '
        'stays everywhere, sign in again with only the password', (tester) async {
      await open(tester, dav: dav.client, prefs: noGoogle);
      expect(shown('Dentist'), findsOneWidget, reason: 'worked at first');
      expect(kept, findsNothing);
      await settle(tester); // the saved copy reaches the database

      await refusedByServer(tester);
      expect(
          find.text('iCloud refused the password for her. It may have been changed or removed. '
              'Your events are kept on this device; new ones will be sent once you sign in.'),
          findsOneWidget);
      await expectNoticeAcrossSwipes(tester, swipes: 10);
      expect(shown('Dentist'), findsOneWidget, reason: 'saved events stay');
      for (final view in ['Month', 'Year', 'Notes', 'Week']) {
        await openMenuItem(tester, view);
        expect(kept, findsOneWidget, reason: view);
      }

      // Nothing is wiped: the account is still saved, flagged.
      final p = await SharedPreferences.getInstance();
      expect(p.getString('caldav_url'), 'https://caldav.icloud.example/cal');
      expect(p.getString('caldav_user'), 'her');
      expect(p.getBool('caldav_refused'), isTrue);

      await addOnTuesday(tester, 'Made while signed out');
      expect(dav.puts, isEmpty);
      expect(shown('Made while signed out'), findsOneWidget);
      expect(CalendarOutbox.instance.queued.value, greaterThan(0));

      await openSettings(tester);
      expect(kept, findsOneWidget);
      expect(find.text('her'), findsWidgets);
      expect(find.text('Sign in again'), findsOneWidget);
      await tester.pageBack();
      await settle(tester, wait: const Duration(seconds: 1));

      // A restart: still told, and the server is not asked again.
      await open(tester, dav: dav.client, restart: true);
      final asked = dav.calls.length;
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(refusedText, findsOneWidget, reason: 'after a restart');
      expect(shown('Dentist'), findsOneWidget);
      expect(shown('Made while signed out'), findsOneWidget, reason: 'still waiting');
      expect(dav.calls.length, asked, reason: 'no password left to try');

      // Sign in again: the setup opens with server and user filled in.
      dav.reject = false;
      await tester.tap(find.text('Sign in'));
      await settle(tester, wait: const Duration(seconds: 1));
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('her')),
          findsWidgets,
          reason: 'user filled in');
      expect(
          find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('https://caldav.icloud.example/cal')),
          findsOneWidget,
          reason: 'server filled in');
      await tester.enterText(find.widgetWithText(TextField, 'App password'), 'new-password');
      await tester.tap(find.text('Connect'));
      for (var i = 0; i < 10 && kept.evaluate().isNotEmpty; i++) {
        await settle(tester, rounds: 5);
      }
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing, reason: 'gone once she signed in');
      expect(dav.puts, ['Made while signed out'], reason: 'sent, once');
      expect(shown('Dentist'), findsOneWidget);
      expect(shown('Made while signed out'), findsOneWidget);
      final after = await SharedPreferences.getInstance();
      expect(after.getBool('caldav_refused'), isNull);
      expect(after.getString('caldav_pass'), 'new-password');
    });

    testWidgets('a wrong password typed in the dialog does not sign out the saved account',
        (tester) async {
      await open(tester, dav: dav.client, prefs: noGoogle);
      await refusedByServer(tester);
      await tester.tap(find.text('Sign in'));
      await settle(tester, wait: const Duration(seconds: 1));
      await tester.enterText(find.widgetWithText(TextField, 'App password'), 'still-wrong');
      await tester.tap(find.text('Connect'));
      await settle(tester, wait: const Duration(seconds: 1));
      expect(find.text('Wrong username or password.'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'she can try again');
      expect(kept, findsOneWidget);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('caldav_pass'), 'x', reason: 'the saved login is untouched');
    });

    testWidgets('a refusal found by a background read shows at once', (tester) async {
      await open(tester, dav: dav.client, prefs: noGoogle);
      dav.reject = true;
      final account = current!.slots.firstWhere((a) => a.dav != null);
      await tester.runAsync(() async {
        try {
          await account.provider.inner.listEvents(monday, monday.add(const Duration(days: 7)));
        } catch (_) {}
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(refusedText, findsOneWidget);
    });

    testWidgets('a refusal found by adding an event shows at once, and the event waits',
        (tester) async {
      await open(tester, dav: dav.client, prefs: noGoogle);
      dav.reject = true;
      await addOnTuesday(tester, 'Made just now');
      expect(refusedText, findsOneWidget);
      expect(dav.puts, isEmpty);
      expect(shown('Made just now'), findsOneWidget);
      expect(CalendarOutbox.instance.queued.value, greaterThan(0));
      await finish(tester);
    });

    testWidgets('removing the account in Settings takes the notice away', (tester) async {
      await open(tester, dav: dav.client, prefs: noGoogle);
      await refusedByServer(tester);
      expect(kept, findsOneWidget);
      await openSettings(tester);
      await tester.tap(find.byTooltip('Remove account'));
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing);
      final p = await SharedPreferences.getInstance();
      expect(p.getBool('caldav_refused'), isNull);
      expect(p.getString('caldav_url'), isNull);
      await tester.pageBack();
      await settle(tester, wait: const Duration(seconds: 1));
      expect(kept, findsNothing);
    });

    testWidgets('Google and iCloud both signed out: each is listed, with its own button',
        (tester) async {
      await open(tester, dav: dav.client);
      googleRefusesNow();
      dav.reject = true;
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(kept, findsNWidgets(2));
      expect(ended, findsOneWidget);
      expect(refusedText, findsOneWidget);
      expect(find.text('Sign in'), findsNWidgets(2));

      // Signing in to one leaves the other's notice.
      google.refuse = null;
      await tester.tap(find.text('Sign in').last); // (iCloud is listed first)
      for (var i = 0; i < 20 && ended.evaluate().isNotEmpty; i++) {
        await settle(tester, rounds: 5);
      }
      await settle(tester);
      expect(kept, findsNWidgets(1));
      expect(refusedText, findsOneWidget);
      await finish(tester);
    });
  });

  group('the notice fits the screen', () {
    for (final (name, size) in <(String, Size)>[
      ('phone', const Size(400, 850)),
      ('iPad', const Size(820, 1180)),
      ('tablet', const Size(1280, 800)),
      ('Mac', const Size(1440, 900)),
    ]) {
      testWidgets('on a $name, Google and iCloud both signed out', (tester) async {
        final dav = _Dav(monday);
        await open(tester, dav: dav.client, size: size);
        googleRefusesNow();
        dav.reject = true;
        await key(tester, LogicalKeyboardKey.arrowRight);
        await key(tester, LogicalKeyboardKey.arrowLeft);
        expect(kept, findsNWidgets(2));
        final banner = tester.getRect(find.byType(SignedOutBanner));
        expect(banner.left, greaterThanOrEqualTo(0));
        expect(banner.right, lessThanOrEqualTo(size.width));
        for (final f in [ended, find.textContaining('iCloud refused'), find.text('Sign in')]) {
          for (var i = 0; i < f.evaluate().length; i++) {
            final r = tester.getRect(f.at(i));
            expect(r.left, greaterThanOrEqualTo(0), reason: '$name: $f');
            expect(r.right, lessThanOrEqualTo(size.width), reason: '$name: $f');
            expect(r.bottom, lessThanOrEqualTo(size.height), reason: '$name: $f');
          }
        }
        // The week is still there under it.
        expect(banner.height, lessThan(size.height / 2), reason: name);
        google.refuse = null;
        dav.reject = false;
      });
    }
  });
}
