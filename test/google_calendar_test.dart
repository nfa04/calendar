import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/net_errors.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("a calendar's default reminders: only the pop-ups", () {
    expect(
        GoogleCalendarProvider.popupReminders([
          {'method': 'email', 'minutes': 1440},
          {'method': 'popup', 'minutes': 30},
          {'method': 'popup', 'minutes': 10},
        ]),
        [const Duration(minutes: 10), const Duration(minutes: 30)]);
    expect(GoogleCalendarProvider.popupReminders(null), isEmpty);
  });

  test('parses a timed event, skipping the user themself as a guest', () {
    final e = GoogleCalendarProvider.parseEvent({
      'id': 'abc',
      'summary': 'Dinner',
      'location': 'Home',
      'start': {'dateTime': '2026-12-01T18:00:00+01:00'},
      'end': {'dateTime': '2026-12-01T20:00:00+01:00'},
      'attendees': [
        {'email': 'me@x.com', 'self': true},
        {'email': 'a@x.com', 'displayName': 'Anna'},
      ],
    }, 'google:me@x.com')!;
    expect(e.isAllDay, false);
    expect(e.start.toUtc(), DateTime.utc(2026, 12, 1, 17));
    expect(e.attendees.single.email, 'a@x.com');
    expect(e.calendarId, 'google:me@x.com');
  });

  test('all-day events keep Google\'s exclusive end date', () {
    final e = GoogleCalendarProvider.parseEvent({
      'id': 'd',
      'start': {'date': '2026-12-24'},
      'end': {'date': '2026-12-26'},
    }, 'google:c')!;
    expect(e.isAllDay, true);
    expect(e.start, DateTime(2026, 12, 24));
    expect(e.end, DateTime(2026, 12, 26));
    expect(e.title, '');
  });

  test('cancelled events are dropped', () {
    expect(
        GoogleCalendarProvider.parseEvent({'id': 'x', 'status': 'cancelled'}, 'google:c'),
        isNull);
  });

  test('time fields null the unused kind so PATCH can switch', () {
    final f = GoogleCalendarProvider.timeFields(
        DateTime(2026, 12, 24), DateTime(2026, 12, 25), true);
    expect(f['start'], {'date': '2026-12-24', 'dateTime': null});
  });

  test('loopback sign-in: browser redirect to 127.0.0.1 is exchanged for tokens', () async {
    SharedPreferences.setMockInitialValues({});
    Map<String, String>? tokenBody;
    final idToken =
        'x.${base64Url.encode(utf8.encode(jsonEncode({'email': 'me@x.com'})))}.y';
    final google = GoogleCalendarProvider(
      clientId: 'id.apps.googleusercontent.com',
      clientSecret: 'secret',
      client: MockClient((r) async {
        tokenBody = r.bodyFields;
        return http.Response(
            jsonEncode({
              'access_token': 'at',
              'refresh_token': 'rt',
              'expires_in': 3600,
              'id_token': idToken,
            }),
            200);
      }),
      // The "browser": reads the sign-in URL and follows its redirect.
      openBrowser: (url) async {
        final q = url.queryParameters;
        expect(q['code_challenge_method'], 'S256');
        expect(q['scope'], contains('auth/calendar'));
        final cb = Uri.parse(q['redirect_uri']!)
            .replace(queryParameters: {'code': 'abc', 'state': q['state']!});
        final c = HttpClient();
        await (await c.getUrl(cb)).close();
        c.close();
      },
    );
    expect(await google.signIn(), true);
    expect(google.signedIn, true);
    expect(google.email, 'me@x.com');
    expect(tokenBody!['code'], 'abc');
    expect(tokenBody!['client_secret'], 'secret');
    expect(tokenBody!['code_verifier'], isNotEmpty);
    expect(tokenBody!['redirect_uri'], startsWith('http://127.0.0.1:'));
  });

  test('reads reminders, busy/free and the link', () {
    final e = GoogleCalendarProvider.parseEvent({
      'id': 'r',
      'start': {'dateTime': '2026-12-01T18:00:00Z'},
      'end': {'dateTime': '2026-12-01T19:00:00Z'},
      'reminders': {
        'useDefault': false,
        'overrides': [
          {'method': 'popup', 'minutes': 60},
          {'method': 'email', 'minutes': 10},
        ],
      },
      'transparency': 'transparent',
      'source': {'url': 'https://x.example', 'title': 'x'},
      'recurringEventId': 'series',
    }, 'google:c')!;
    expect(e.extras.reminders, [const Duration(minutes: 10), const Duration(hours: 1)]);
    expect(e.extras.busy, isFalse);
    expect(e.extras.url, 'https://x.example');
    expect(e.recurring, isTrue);
    final d = GoogleCalendarProvider.parseEvent({
      'id': 'd',
      'start': {'date': '2026-12-24'},
      'end': {'date': '2026-12-25'},
      'reminders': {'useDefault': true},
    }, 'google:c')!;
    expect(d.extras.reminders, isNull, reason: "the calendar's default");
    expect(d.extras.busy, isTrue);
  });

  group('with a signed-in account', () {
    late GoogleCalendarProvider google;
    final calls = <String>[];
    final bodies = <String, Map<String, dynamic>>{};
    final stored = <String, Map<String, dynamic>>{};

    setUp(() async {
      calls.clear();
      bodies.clear();
      stored
        ..clear()
        ..['inst'] = {
          'id': 'inst',
          'recurringEventId': 'series',
          'start': {'dateTime': '2026-12-01T18:00:00Z'},
          'end': {'dateTime': '2026-12-01T19:00:00Z'},
        }
        ..['series'] = {
          'id': 'series',
          'recurrence': ['RRULE:FREQ=WEEKLY'],
          'start': {'dateTime': '2026-11-24T18:00:00Z', 'timeZone': 'Europe/Zurich'},
          'end': {'dateTime': '2026-11-24T19:00:00Z', 'timeZone': 'Europe/Zurich'},
        }
        ..['single'] = {
          'id': 'single',
          'start': {'dateTime': '2026-12-02T18:00:00Z'},
          'end': {'dateTime': '2026-12-02T19:00:00Z'},
        };
      SharedPreferences.setMockInitialValues(
          {'google_refresh': 'rt', 'google_email': 'me@x.com'});
      google = GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        client: MockClient((r) async {
          if (r.url.host == 'oauth2.googleapis.com') {
            return http.Response(jsonEncode({'access_token': 'at', 'expires_in': 3600}), 200);
          }
          final path = r.url.path.replaceFirst('/calendar/v3', '');
          calls.add('${r.method} $path');
          if (path == '/users/me/settings/timezone') {
            return http.Response(jsonEncode({'value': 'Europe/Zurich'}), 200);
          }
          final id = path.split('/').last;
          if (r.body.isNotEmpty) bodies['${r.method} $id'] = jsonDecode(r.body) as Map<String, dynamic>;
          if (r.method == 'POST') return http.Response(jsonEncode({'id': 'new'}), 200);
          final ev = stored[id];
          return ev == null
              ? http.Response('{}', 404)
              : http.Response(jsonEncode(ev), 200);
        }),
      );
      await google.load();
    });

    CalendarEvent event(String id) =>
        GoogleCalendarProvider.parseEvent(stored[id]!, 'google:me@x.com')!;

    test("an occurrence's details include its series' repeat", () async {
      final e = await google.loadDetails(event('inst'));
      expect(e.extras.repeat, 'FREQ=WEEKLY');
      expect(e.recurring, isTrue);
    });

    test('a new repeat goes to the series; the rest to the occurrence', () async {
      await google.updateEvent(event('inst'),
          title: 'Renamed',
          extras: const EventExtras(repeat: 'FREQ=DAILY', busy: false));
      expect(bodies['PATCH series']!['recurrence'], ['RRULE:FREQ=DAILY']);
      expect(bodies['PATCH series']!['start']['timeZone'], 'Europe/Zurich');
      expect(bodies['PATCH inst']!['summary'], 'Renamed');
      expect(bodies['PATCH inst']!['transparency'], 'transparent');
      expect(bodies['PATCH inst']!.containsKey('recurrence'), isFalse);
    });

    test('a single event can be made to repeat, in the account\'s time zone', () async {
      await google.updateEvent(event('single'),
          extras: const EventExtras(
              repeat: 'FREQ=MONTHLY', reminders: [Duration(minutes: 30)], url: ''));
      expect(bodies['PATCH single']!['recurrence'], ['RRULE:FREQ=MONTHLY']);
      expect(bodies['PATCH single']!['start']['timeZone'], 'Europe/Zurich');
      // All in one change.
      expect(calls.where((c) => c.startsWith('PATCH')), hasLength(1));
      expect(bodies['PATCH single']!['reminders']['overrides'], [
        {'method': 'popup', 'minutes': 30},
      ]);
      expect(bodies['PATCH single']!.containsKey('source'), isTrue);
      expect(bodies['PATCH single']!['source'], isNull, reason: 'link removed');
    });

    test('new events carry reminders, repeat, busy/free and link', () async {
      await google.createEvent(
        title: 'Run',
        start: DateTime.utc(2026, 12, 3, 7),
        end: DateTime.utc(2026, 12, 3, 8),
        calendarId: 'google:me@x.com',
        extras: const EventExtras(
            reminders: [Duration(minutes: 10)],
            repeat: 'FREQ=WEEKLY',
            busy: false,
            url: 'https://run.example'),
      );
      final b = bodies['POST events']!;
      expect(b['recurrence'], ['RRULE:FREQ=WEEKLY']);
      expect(b['start']['timeZone'], 'Europe/Zurich');
      expect(b['reminders'], {
        'useDefault': false,
        'overrides': [
          {'method': 'popup', 'minutes': 10},
        ],
      });
      expect(b['transparency'], 'transparent');
      expect(b['source']['url'], 'https://run.example');
    });
  });

  group('a read never fails silently', () {
    late GoogleCalendarProvider google;
    // What the token endpoint and each calendar's events answer.
    late http.Response Function() token;
    late Map<String, Future<http.Response> Function()> events;

    http.Response ok(Object body) => http.Response(jsonEncode(body), 200);
    Map<String, Object> timed(String id, String title) => {
          'id': id,
          'summary': title,
          'start': {'dateTime': '2026-12-01T09:00:00Z'},
          'end': {'dateTime': '2026-12-01T10:00:00Z'},
        };

    setUp(() async {
      SharedPreferences.setMockInitialValues(
          {'google_refresh': 'rt', 'google_email': 'me@x.com'});
      token = () => ok({'access_token': 'at', 'expires_in': 3600});
      events = {
        'me@x.com': () async => ok({'items': [timed('a', 'Mine')]}),
        'work': () async => ok({'items': [timed('b', 'Work')]}),
      };
      google = GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        requestTimeout: const Duration(milliseconds: 200),
        client: MockClient((r) async {
          if (r.url.host == 'oauth2.googleapis.com') return token();
          final path = r.url.path.replaceFirst('/calendar/v3', '');
          if (path == '/users/me/calendarList') {
            return ok({
              'items': [
                {'id': 'me@x.com', 'summary': 'Me', 'accessRole': 'owner'},
                {'id': 'work', 'summary': 'Work', 'accessRole': 'owner'},
              ]
            });
          }
          final cal = Uri.decodeComponent(path.split('/')[2]);
          return events[cal]!();
        }),
      );
      await google.load();
    });

    final from = DateTime(2026, 11, 30), to = DateTime(2026, 12, 7);

    test('all calendars answer: all events', () async {
      final got = await google.listEvents(from, to);
      expect(got.map((e) => e.title), unorderedEquals(['Mine', 'Work']));
    });

    test('one calendar failing is reported, with the others\' events', () async {
      events['work'] = () async => http.Response(
          jsonEncode({'error': {'message': 'Forbidden'}}), 403);
      final e = await google
          .listEvents(from, to)
          .then<PartialReadException?>((_) => null, onError: (Object e) => e as PartialReadException);
      expect(e, isNotNull, reason: 'not an empty calendar without a word');
      expect(e!.events.map((x) => x.title), ['Mine']);
      expect(e.failedCalendars, {'google:work'});
      expect(e.message, contains('Work'));
      expect(e.offline, isFalse);
    });

    test('a token that cannot be renewed is reported, not read as "no events"', () async {
      await google.listCalendars(); // the calendar list is kept for a while
      // The hour is up and Google refuses to renew it (but not invalid_grant).
      token = () => http.Response(
          jsonEncode({'error': 'unauthorized_client', 'error_description': 'Unauthorized'}), 400);
      // Force the access token to be renewed.
      events['me@x.com'] = () async => http.Response('', 401);
      events['work'] = () async => http.Response('', 401);
      await expectLater(google.listEvents(from, to), throwsA(isA<PartialReadException>()));
    });

    test('a token answer that is not JSON is a calendar error, not a crash', () async {
      events['me@x.com'] = () async => http.Response('', 401);
      events['work'] = () async => http.Response('', 401);
      token = () => http.Response('<html>Wi-Fi login</html>', 200);
      final e = await google
          .listEvents(from, to)
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<CalendarException>(), reason: 'not a FormatException');
      expect((e as CalendarException).offline, isTrue);
      expect(e.noConnection, isFalse, reason: 'said, not hidden');
    });

    test('an answer that stalls times out instead of hanging', () async {
      events['work'] = () => Completer<http.Response>().future; // never answers
      final e = await google
          .listEvents(from, to)
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<PartialReadException>());
      expect((e as PartialReadException).events.map((x) => x.title), ['Mine']);
      expect(e.offline, isTrue);
      expect(e.noConnection, isFalse);
    });

    test('one odd event skips that event, not its calendar', () async {
      events['me@x.com'] = () async => ok({
            'items': [
              timed('a', 'Mine'),
              {'id': 42, 'start': {'date': 'x'}, 'end': {'date': 'y'}},
            ]
          });
      final got = await google.listEvents(from, to);
      expect(got.map((e) => e.title), unorderedEquals(['Mine', 'Work']));
    });

    test('no connection at all is told apart from Google failing', () {
      expect(isNoConnection(
          const SocketException('Failed host lookup: www.googleapis.com')), isTrue);
      expect(isNoConnection(TimeoutException('slow')), isFalse);
    });
  });
}
