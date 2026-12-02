import 'dart:async';
import 'dart:convert';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoDevice implements CalendarProvider {
  @override
  bool get isAvailable => false;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

/// A CalDAV server with one calendar called [name], logging what it was asked.
http.Client _server(String name, List<http.Request> seen) => MockClient((req) async {
      seen.add(req);
      if (req.method == 'PROPFIND' && req.url.path == '/dav/') {
        return http.Response(
            '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><c:calendar-home-set><d:href>/dav/cals/</d:href></c:calendar-home-set></d:prop></d:propstat></d:response></d:multistatus>',
            207);
      }
      if (req.method == 'PROPFIND' && req.url.path == '/dav/cals/') {
        return http.Response(
            '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>/dav/cals/$name/</d:href><d:propstat><d:prop><d:displayname>$name</d:displayname><d:resourcetype><d:collection/><c:calendar/></d:resourcetype><c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set></d:prop></d:propstat></d:response></d:multistatus>',
            207);
      }
      if (req.method == 'REPORT') {
        return http.Response('<d:multistatus xmlns:d="DAV:"/>', 207);
      }
      return http.Response('', 201);
    });

void main() {
  late List<http.Request> seenA, seenB;
  late CalendarAccounts accounts;

  setUp(() async {
    seenA = [];
    seenB = [];
    SharedPreferences.setMockInitialValues({
      'caldav_url': 'https://a.org/dav/',
      'caldav_user': 'ann',
      'caldav_pass': 'x',
      'extra_accounts': ['caldav:b1b1'],
      'caldav_url_b1b1': 'https://b.org/dav/',
      'caldav_user_b1b1': 'bob',
      'caldav_pass_b1b1': 'y',
    });
    accounts = CalendarAccounts(
      firstDav: CalDavProvider(client: _server('Home', seenA)),
      firstGoogle: GoogleCalendarProvider(),
      newDav: (id) => CalDavProvider(client: _server('Work', seenB), accountId: id),
    );
    await accounts.load();
  });

  test('saved extra accounts come back, each with its own ids', () {
    expect(accounts.set.map((a) => a.label), ['ann', 'bob']);
    expect(accounts.set.map((a) => a.idPrefix), ['caldav:', 'caldav-b1b1:']);
    expect(accounts.owner('caldav-b1b1:https://b.org/x')?.label, 'bob');
    expect(accounts.owner('caldav:https://a.org/x')?.label, 'ann');
    expect(accounts.owner('device-id-7'), isNull);
  });

  test('calendars of two accounts are merged and route by prefix', () async {
    final cp = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
    final cals = await cp.listCalendars();
    expect(cals.map((c) => c.name).toSet(), {'Home', 'Work'});
    final work = cals.firstWhere((c) => c.name == 'Work');
    expect(work.id, startsWith('caldav-b1b1:'));

    await cp.createEvent(
        title: 'x',
        start: DateTime(2026, 1, 2, 9),
        end: DateTime(2026, 1, 2, 10),
        calendarId: work.id);
    expect(seenB.any((r) => r.method == 'PUT'), isTrue);
    expect(seenA.any((r) => r.method == 'PUT'), isFalse);
  });

  test('a calendar of a removed account is refused, not sent elsewhere', () async {
    final cp = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
    final gone = CalendarEvent(
        id: 'caldav-zzzz:e',
        calendarId: 'caldav-zzzz:c',
        title: '',
        start: DateTime(2026),
        end: DateTime(2026));
    expect(() => cp.loadDetails(gone), throwsA(isA<CalendarException>()));
  });

  test('new calendars can go to any account', () async {
    final cp = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
    expect(cp.creatableTargets.map((t) => t.label),
        ['CalDAV · ann', 'CalDAV · bob']);
    final id = await cp.createCalendar(
        name: 'Trips', target: accounts.set.last.key);
    expect(id, startsWith('caldav-b1b1:'));
    expect(seenB.any((r) => r.method == 'MKCALENDAR'), isTrue);
    expect(seenA.any((r) => r.method == 'MKCALENDAR'), isFalse);
  });

  test('adding keeps the account, removing forgets it', () async {
    final blank = accounts.blank(AccountKind.caldav);
    expect(blank.dav!.accountId, isNotNull); // both slots are in use
    await blank.dav!.save(const CalDavConfig(url: 'https://c.org/dav/', username: 'cy', password: 'z'));
    await accounts.keep(blank);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('extra_accounts'), hasLength(2));

    await accounts.remove(blank);
    expect(prefs.getStringList('extra_accounts'), ['caldav:b1b1']);
    expect(prefs.getString('caldav_url_${blank.dav!.accountId}'), isNull);

    // The first account's slot stays, empty, so its ids keep working.
    await accounts.remove(accounts.set.first);
    expect(accounts.set.map((a) => a.label), ['bob']);
    expect(accounts.blank(AccountKind.caldav).dav!.accountId, isNull);
  });

  test('the same login cannot be added twice', () {
    final blank = accounts.blank(AccountKind.caldav);
    expect(accounts.isDuplicate(blank, url: 'https://a.org/dav/', user: 'ann'), isTrue);
    expect(accounts.isDuplicate(blank, url: 'https://a.org/dav/', user: 'other'), isFalse);
  });

  test('the notebook lives in the first set-up account', () {
    expect(accounts.notebook?.label, 'ann');
  });

  test('a CalDAV server that stalls does not hold up the Google events', () async {
    SharedPreferences.setMockInitialValues({
      'caldav_url': 'https://icloud.example/dav/',
      'caldav_user': 'ann',
      'caldav_pass': 'x',
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
    });
    final googleReads = <String>[];
    final stalled = CalendarAccounts(
      // Answers nothing, ever (a connection left hanging after sleep).
      firstDav: CalDavProvider(
          client: MockClient((_) => Completer<http.Response>().future)),
      firstGoogle: GoogleCalendarProvider(
        clientId: 'id',
        clientSecret: 's',
        client: MockClient((r) async {
          if (r.url.host == 'oauth2.googleapis.com') {
            return http.Response(jsonEncode({'access_token': 'at', 'expires_in': 3600}), 200);
          }
          googleReads.add(r.url.path);
          if (r.url.path.endsWith('/calendarList')) {
            return http.Response(
                jsonEncode({
                  'items': [
                    {'id': 'me@x.com', 'summary': 'Me', 'accessRole': 'owner'}
                  ]
                }),
                200);
          }
          return http.Response(
              jsonEncode({
                'items': [
                  {
                    'id': 'a',
                    'summary': 'Made on the Mac',
                    'start': {'dateTime': '2026-12-01T09:00:00Z'},
                    'end': {'dateTime': '2026-12-01T10:00:00Z'},
                  }
                ]
              }),
              200);
        }),
      ),
    );
    await stalled.load();
    final was = CompositeCalendarProvider.accountTimeout;
    CompositeCalendarProvider.accountTimeout = const Duration(milliseconds: 300);
    addTearDown(() => CompositeCalendarProvider.accountTimeout = was);

    final cp = CompositeCalendarProvider(device: _NoDevice(), accounts: stalled);
    final r = await cp
        .readEvents(DateTime(2026, 11, 30), DateTime(2026, 12, 7))
        .timeout(const Duration(seconds: 5));
    expect(r.events.map((e) => e.title), ['Made on the Mac']);
    expect(r.problem, isNotNull, reason: 'the stuck account is mentioned');
  });
}
