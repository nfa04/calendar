import 'dart:convert';
import 'dart:io';

import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
