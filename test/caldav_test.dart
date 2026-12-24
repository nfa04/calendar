import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/ical.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:io';
import 'support/fake_caldav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _ics = '''BEGIN:VCALENDAR\r
VERSION:2.0\r
BEGIN:VEVENT\r
UID:abc@x\r
DTSTART:20260105T090000Z\r
DTEND:20260105T100000Z\r
SUMMARY:Team\\, sync\r
DESCRIPTION:Line one\\nLine two that is quite long and gets folded by some\r
 server\r
LOCATION:Room 4\r
ATTENDEE;CN="Ada L":mailto:ada@x.org\r
BEGIN:VALARM\r
TRIGGER:-PT15M\r
END:VALARM\r
END:VEVENT\r
END:VCALENDAR\r
''';

const _multi = '''<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/">
<d:response><d:href>/dav/cals/work/</d:href><d:propstat><d:prop>
<d:displayname>Work</d:displayname><a:calendar-color>#FF0000FF</a:calendar-color>
<d:resourcetype><d:collection/><c:calendar/></d:resourcetype>
<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>
</d:prop></d:propstat></d:response></d:multistatus>''';

void main() {
  test('parses events', () {
    final e = parseEvents(_ics, id: 'i', calendarId: 'c').single;
    expect(e.title, 'Team, sync');
    expect(e.start, DateTime.utc(2026, 1, 5, 9).toLocal());
    expect(e.description, startsWith('Line one\nLine two'));
    expect(e.description, endsWith('by some' 'server'));
    expect(e.location, 'Room 4');
    expect(e.attendees.single.email, 'ada@x.org');
    expect(e.attendees.single.name, 'Ada L');
  });

  test('parses all-day dates', () {
    final e = parseEvents(
        'BEGIN:VEVENT\nDTSTART;VALUE=DATE:20260301\nSUMMARY:Day\nEND:VEVENT',
        id: 'i',
        calendarId: 'c')
        .single;
    expect(e.isAllDay, isTrue);
    expect(e.end, DateTime(2026, 3, 2));
  });

  test('editing keeps unrelated properties and changes the given ones', () {
    final out = applyEdits(_ics,
        title: 'New; title', location: '', attendees: [const Attendee(email: 'b@x.org')]);
    expect(out, contains('VALARM'));
    expect(out, contains(r'SUMMARY:New\; title'));
    expect(out.indexOf('SUMMARY'), lessThan(out.indexOf('VALARM')));
    expect(out, isNot(contains('LOCATION')));
    expect(out, contains('mailto:b@x.org'));
    expect(out, isNot(contains('ada@x.org')));
    expect(out, contains('DTSTART:20260105T090000Z'));
    final e = parseEvents(out, id: 'i', calendarId: 'c').single;
    expect(e.title, 'New; title');
  });

  test('time edits and repeating events', () {
    final moved = applyEdits(_ics,
        start: DateTime.utc(2026, 1, 6, 9), end: DateTime.utc(2026, 1, 6, 10));
    expect(moved, contains('DTSTART:20260106T090000Z'));
    final rec = _ics.replaceFirst('SUMMARY', 'RRULE:FREQ=DAILY\r\nSUMMARY');
    expect(() => applyEdits(rec, start: DateTime.utc(2026, 1, 6)),
        throwsA(isA<CalendarException>()));
    expect(applyEdits(rec, title: 'ok'), contains('SUMMARY:ok'));
    // So the editor doesn't offer what the server would refuse.
    expect(parseEvents(rec, id: 'i', calendarId: 'c').first.canChangeOccurrence,
        isFalse);
    expect(parseEvents(_ics, id: 'i', calendarId: 'c').single.canChangeOccurrence,
        isTrue);
  });

  test('reads reminders, repeat, busy/free and link; alarms keep to themselves', () {
    const ics = 'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:r\r\n'
        'DTSTART:20260105T090000Z\r\nDTEND:20260105T100000Z\r\nSUMMARY:Run\r\n'
        'RRULE:FREQ=WEEKLY\r\nTRANSP:TRANSPARENT\r\nURL:https://run.example\r\n'
        'BEGIN:VALARM\r\nACTION:DISPLAY\r\nDESCRIPTION:Alarm text\r\nTRIGGER:-PT1H\r\nEND:VALARM\r\n'
        'BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER;VALUE=DATE-TIME:20260105T080000Z\r\nEND:VALARM\r\n'
        'BEGIN:VALARM\r\nTRIGGER:-P1D\r\nEND:VALARM\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n';
    final e = parseEvents(ics, id: 'i', calendarId: 'c').single;
    expect(e.extras.reminders, [const Duration(hours: 1), const Duration(days: 1)]);
    expect(e.extras.repeat, 'FREQ=WEEKLY');
    expect(Repeat.of(e.extras.repeat!), Repeat.weekly);
    expect(e.extras.busy, isFalse);
    expect(e.extras.url, 'https://run.example');
    expect(e.recurring, isTrue);
    expect(e.description, isNull, reason: "the alarm's text is not the event's");

    final plain = parseEvents(_ics, id: 'i', calendarId: 'c').single;
    expect(plain.extras.reminders, [const Duration(minutes: 15)]);
    expect(plain.extras.busy, isTrue);
    expect(plain.recurring, isFalse);
  });

  test('editing reminders, repeat, busy/free and link', () {
    final out = applyEdits(_ics,
        description: '',
        extras: const EventExtras(
            reminders: [Duration(minutes: 10), Duration(days: 2)],
            repeat: 'FREQ=MONTHLY',
            busy: false,
            url: 'https://x.example'));
    final e = parseEvents(out, id: 'i', calendarId: 'c').single;
    expect(e.extras.reminders, [const Duration(minutes: 10), const Duration(days: 2)]);
    expect(e.extras.repeat, 'FREQ=MONTHLY');
    expect(e.extras.busy, isFalse);
    expect(e.extras.url, 'https://x.example');
    expect('BEGIN:VALARM'.allMatches(out), hasLength(2), reason: 'the old alarm went');
    expect(out, contains('TRIGGER:-P2D'));
    // Properties stay before the alarms.
    expect(out.indexOf('RRULE'), lessThan(out.indexOf('BEGIN:VALARM')));

    // Leaving them alone keeps them; ending the repeat removes the rule, and
    // then the time may change too.
    final kept = applyEdits(out, title: 'x');
    expect(parseEvents(kept, id: 'i', calendarId: 'c').single.extras.reminders, hasLength(2));
    final once = applyEdits(out,
        start: DateTime.utc(2026, 1, 7, 9),
        end: DateTime.utc(2026, 1, 7, 10),
        extras: const EventExtras(repeat: '', url: '', reminders: []));
    final o = parseEvents(once, id: 'i', calendarId: 'c').single;
    expect(o.extras.repeat, isNull);
    expect(o.extras.url, isNull);
    expect(o.extras.reminders, isEmpty);
    expect(o.start, DateTime.utc(2026, 1, 7, 9).toLocal());
  });

  test('new events carry their extras, and the main event is found', () {
    final ics = buildEvent(
        uid: 'u',
        title: 'Yoga',
        start: DateTime.utc(2026, 1, 5, 18),
        end: DateTime.utc(2026, 1, 5, 19),
        isAllDay: false,
        extras: const EventExtras(
            reminders: [Duration.zero], repeat: 'FREQ=DAILY', busy: true));
    final withOverride = ics.replaceFirst('END:VCALENDAR',
        'BEGIN:VEVENT\r\nUID:u\r\nRECURRENCE-ID:20260106T180000Z\r\n'
        'DTSTART:20260106T190000Z\r\nDTEND:20260106T200000Z\r\nSUMMARY:Moved\r\nEND:VEVENT\r\nEND:VCALENDAR');
    final main = mainEvent(withOverride, id: 'i', calendarId: 'c')!;
    expect(main.title, 'Yoga');
    expect(main.extras.repeat, 'FREQ=DAILY');
    expect(main.extras.reminders, [Duration.zero]);
    expect(main.extras.busy, isTrue);
  });

  group('CalDAV provider', () {
    late List<http.Request> seen;
    late CalDavProvider dav;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      seen = [];
      dav = CalDavProvider(client: MockClient((req) async {
        seen.add(req);
        final path = req.url.path;
        if (req.method == 'PROPFIND' && path == '/dav/') {
          return http.Response(
              '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><c:calendar-home-set><d:href>/dav/cals/</d:href></c:calendar-home-set></d:prop></d:propstat></d:response></d:multistatus>',
              207);
        }
        if (req.method == 'PROPFIND' && path == '/dav/cals/') {
          return http.Response(_multi, 207);
        }
        if (req.method == 'REPORT') {
          return http.Response(
              '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>/dav/cals/work/abc.ics</d:href><d:propstat><d:prop><c:calendar-data>${_ics.replaceAll('<', '&lt;')}</c:calendar-data></d:prop></d:propstat></d:response></d:multistatus>',
              207);
        }
        if (req.method == 'GET') {
          return http.Response(_ics, 200, headers: {'etag': '"1"'});
        }
        return http.Response('', 201);
      }));
      await dav.save(const CalDavConfig(
          url: 'https://x.org/dav/', username: 'u', password: 'p'));
    });

    test('discovers calendars and lists events', () async {
      final cals = await dav.listCalendars();
      expect(cals.single.name, 'Work');
      expect(cals.single.readOnly, isFalse);
      final events =
          await dav.listEvents(DateTime(2026, 1, 1), DateTime(2026, 2, 1));
      expect(events.single.title, 'Team, sync');
      expect(events.single.id, 'caldav:https://x.org/dav/cals/work/abc.ics');
      expect(events.single.calendarId, cals.single.id);
      expect(seen.first.headers['Authorization'], startsWith('Basic '));
    });

    test('creates, updates and deletes', () async {
      await dav.listCalendars();
      final id = await dav.createEvent(
          title: 'New', start: DateTime(2026, 1, 2, 9), end: DateTime(2026, 1, 2, 10));
      final put = seen.lastWhere((r) => r.method == 'PUT');
      expect(id, 'caldav:${put.url}');
      expect(put.url.path, startsWith('/dav/cals/work/'));
      expect(put.headers['If-None-Match'], '*');
      expect(put.body, contains('SUMMARY:New'));

      final event = (await dav.listEvents(DateTime(2026, 1, 1), DateTime(2026, 2, 1))).single;
      await dav.updateEvent(event, title: 'Renamed');
      final upd = seen.lastWhere((r) => r.method == 'PUT');
      expect(upd.headers['If-Match'], '"1"');
      expect(upd.body, contains('SUMMARY:Renamed'));

      await dav.deleteEvent(event);
      expect(seen.last.method, 'DELETE');
    });

    test('creates a calendar in the home with MKCALENDAR', () async {
      final id = await dav.createCalendar(name: 'Trips & <more>', colorHex: '#33B679');
      final mk = seen.lastWhere((r) => r.method == 'MKCALENDAR');
      expect(mk.url.path, startsWith('/dav/cals/'));
      expect(mk.body, contains('<d:displayname>Trips &amp; &lt;more&gt;</d:displayname>'));
      expect(mk.body, contains('#33B679'));
      expect(id, 'caldav:${mk.url}');
    });
  });

  group('CalDAV against a fake server', () {
    late FakeCalDav server;
    late CalDavProvider dav;
    late PlannerStore store;
    late OfflineCalendar offline;
    final from = DateTime(2026, 12, 1), to = DateTime(2026, 12, 8);

    setUp(() async {
      ProblemCenter.instance.reset();
      SharedPreferences.setMockInitialValues({});
      server = FakeCalDav();
      server.calendar('home').events['a.ics'] =
          FakeCalDav.ics('a', 'Dentist', DateTime.utc(2026, 12, 2, 9), DateTime.utc(2026, 12, 2, 10));
      server.calendar('work').events['b.ics'] =
          FakeCalDav.ics('b', 'Standup', DateTime.utc(2026, 12, 3, 9), DateTime.utc(2026, 12, 3, 10));
      dav = CalDavProvider(client: server.client);
      await dav.save(CalDavConfig(url: '${server.base}/dav/', username: 'u', password: 'p'));
      final dir = Directory.systemTemp.createTempSync('caldav_fake');
      addTearDown(() => dir.deleteSync(recursive: true));
      sqfliteFfiInit();
      store = await PlannerStore.open(path: '${dir.path}/planner.db');
      CalendarOutbox.instance.attach(store);
      offline = OfflineCalendar(dav,
          source: dav.sourceKey,
          idPrefix: dav.idPrefix,
          account: () => 'u');
      addTearDown(() async {
        offline.dispose();
        await store.close();
      });
    });

    Future<List<String>> titles() async =>
        ((await offline.read(from, to)).events.map((e) => e.title).toList()..sort());

    for (final answer in [(200, '<html>Wi-Fi login</html>'), (404, ''), (400, 'bad'), (207, 'not xml <<')]) {
      test('B1: REPORT answering ${answer.$1} keeps the saved events and says so', () async {
        expect(await titles(), ['Dentist', 'Standup']);
        for (final c in server.calendars) {
          c.reportAnswer = answer;
        }
        final r = await offline.read(from, to);
        expect(r.events.map((e) => e.title).toList()..sort(), ['Dentist', 'Standup'],
            reason: 'not replaced by "no events"');
        expect(r.warning, isNotNull, reason: 'she is told');
        // And still there on the next read, and when the server is back.
        expect(await titles(), ['Dentist', 'Standup']);
        for (final c in server.calendars) {
          c.reportAnswer = null;
        }
        final back = await offline.read(from, to);
        expect(back.warning, isNull);
        expect(back.events, hasLength(2));
      });
    }

    test('B1: a Wi-Fi login page is "try again later", a 404 is a refusal', () async {
      await dav.listCalendars();
      server.calendar('home').reportAnswer = (200, '<html></html>');
      server.calendar('work').reportAnswer = (200, '<html></html>');
      var e = await dav.listEvents(from, to).then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<PartialReadException>());
      expect((e as CalendarException).offline, isTrue);
      server.calendar('home').reportAnswer = (404, '');
      server.calendar('work').reportAnswer = (404, '');
      e = await dav.listEvents(from, to).then<Object?>((_) => null, onError: (Object e) => e);
      expect((e as CalendarException).offline, isFalse);
    });

    test('B5: one failing calendar does not fail the account', () async {
      expect(await titles(), ['Dentist', 'Standup']);
      server.calendar('work').reportAnswer = (500, '');
      server.calendar('home').events['c.ics'] =
          FakeCalDav.ics('c', 'New', DateTime.utc(2026, 12, 4, 9), DateTime.utc(2026, 12, 4, 10));
      final r = await offline.read(from, to);
      expect(r.events.map((e) => e.title).toList()..sort(), ['Dentist', 'New', 'Standup'],
          reason: 'Home fresh, Work as saved');
      expect(r.warning, contains('Work'));
      final p = await dav.listEvents(from, to).then<Object?>((_) => null, onError: (Object e) => e);
      expect(p, isA<PartialReadException>());
      expect((p as PartialReadException).events.map((e) => e.title).toSet(), {'Dentist', 'New'});
      expect(p.failedCalendars, hasLength(1));
    });

    test('B1: discovery that fails like a Wi-Fi page is offline, so creates queue', () async {
      final fresh = CalDavProvider(client: server.client);
      await fresh.save(CalDavConfig(url: '${server.base}/dav/', username: 'u', password: 'p'));
      server.discoveryAnswer = (200, '<html>login</html>');
      final e = await fresh.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<CalendarException>());
      expect((e as CalendarException).offline, isTrue);
      server.discoveryAnswer = (404, '');
      final f = await fresh.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect((f as CalendarException).offline, isFalse, reason: 'a wrong address is hers to fix');
    });

    test('A6: a create sent twice with one id is one event (412 is done)', () async {
      await dav.listCalendars();
      Future<String> make() => dav.createEvent(
          title: 'Once',
          start: DateTime.utc(2026, 12, 5, 9),
          end: DateTime.utc(2026, 12, 5, 10),
          calendarId: 'caldav:${server.base}/dav/cals/home/',
          extras: const EventExtras(newId: 'dev-123'));
      final a = await make();
      final b = await make();
      expect(b, a);
      expect(a, contains('dev-123'));
      expect(server.calendar('home').events.values.where((v) => v.contains('SUMMARY:Once')), hasLength(1));
      expect(server.calendar('home').events.values.any((v) => v.contains('UID:dev-123')), isTrue);
      expect(server.requests.where((r) => r.method == 'PUT').every((r) => r.headers['If-None-Match'] == '*'), isTrue);
    });

    test('A6: deleting an event that is already gone is done', () async {
      final events = await dav.listEvents(from, to);
      final dentist = events.firstWhere((e) => e.title == 'Dentist');
      await dav.deleteEvent(dentist);
      await dav.deleteEvent(dentist); // the first answer was lost
      expect(server.calendar('home').events, isEmpty);
    });

    test('B4: a redirect to another site is followed without the password', () async {
      final seenElsewhere = <http.Request>[];
      final d = CalDavProvider(client: MockClient((req) async {
        if (req.url.host == 'evil.example') {
          seenElsewhere.add(req);
          return http.Response('', 207);
        }
        return http.Response('', 301, headers: {'location': 'https://evil.example/dav/'});
      }));
      await d.save(CalDavConfig(url: '${server.base}/dav/', username: 'u', password: 'secret'));
      await d.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect(seenElsewhere, isNotEmpty);
      expect(seenElsewhere.every((r) => !r.headers.containsKey('Authorization')), isTrue);
    });

    test('B4: a redirect on the same host over https keeps the password', () async {
      final sent = <String?>[];
      var first = true;
      final d = CalDavProvider(client: MockClient((req) async {
        sent.add(req.headers['Authorization']);
        if (first) {
          first = false;
          return http.Response('', 301, headers: {'location': 'https://${req.url.host}/dav/'});
        }
        return http.Response('', 404);
      }));
      await d.save(const CalDavConfig(url: 'https://x.org/old/', username: 'u', password: 'p'));
      await d.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect(sent.first, isNotNull);
      expect(sent[1], isNotNull, reason: 'same host, https');
    });

    test('a 403 during discovery does not sign her out', () async {
      final d = CalDavProvider(client: MockClient((req) async => http.Response('', 403)));
      await d.save(const CalDavConfig(url: 'https://x.org/dav/', username: 'u', password: 'p'));
      final e = await d.listCalendars().then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<CalendarException>());
      expect(d.needsSignIn, isFalse);
    });

    test('a single 401 is retried; two in a row sign her out', () async {
      var n = 0;
      final methods = <String>[];
      final d = CalDavProvider(client: MockClient((req) async {
        methods.add(req.method);
        if (req.method == 'PUT' && n++ == 0) return http.Response('', 401);
        return http.Response('', 201);
      }));
      await d.save(const CalDavConfig(url: 'https://x.org/dav/', username: 'u', password: 'p'));
      final r = await d.raw('PUT', Uri.parse('https://x.org/dav/a.ics'), body: 'x');
      expect(r.statusCode, 201);
      expect(methods, ['PUT', 'PUT']);
      expect(d.needsSignIn, isFalse);

      final d2 = CalDavProvider(client: MockClient((req) async => http.Response('', 401)));
      await d2.save(const CalDavConfig(url: 'https://x.org/dav/', username: 'u', password: 'p'));
      await d2.raw('PROPFIND', Uri.parse('https://x.org/dav/')).then<Object?>((_) => null, onError: (Object e) => e);
      expect(d2.needsSignIn, isTrue);
    });
  });

  group('an event with a time zone (which has an RRULE for summer time)', () {
    String zoned([String more = '']) => 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n'
        'BEGIN:VTIMEZONE\r\nTZID:Europe/Zurich\r\n'
        'BEGIN:DAYLIGHT\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0200\r\nDTSTART:19810329T020000\r\n'
        'RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU\r\nEND:DAYLIGHT\r\n'
        'BEGIN:STANDARD\r\nTZOFFSETFROM:+0200\r\nTZOFFSETTO:+0100\r\nDTSTART:19961027T030000\r\n'
        'RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n'
        'BEGIN:VEVENT\r\nUID:one\r\nDTSTART;TZID=Europe/Zurich:20260105T090000\r\n'
        'DTEND;TZID=Europe/Zurich:20260105T100000\r\n${more}SUMMARY:Dentist\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n';

    Future<(FakeCalDav, CalDavProvider, CalendarEvent)> open(String ics) async {
      SharedPreferences.setMockInitialValues({});
      final server = FakeCalDav();
      server.calendar('home').events['one.ics'] = ics;
      final d = CalDavProvider(client: server.client);
      await d.save(CalDavConfig(url: '${server.base}/dav/', username: 'u', password: 'p'));
      final e = (await d.listEvents(DateTime(2026), DateTime(2026, 2))).single;
      return (server, d, e);
    }

    test('that does not repeat can be moved and deleted', () async {
      final (server, d, e) = await open(zoned());
      final start = DateTime(2026, 1, 6, 11);
      await d.updateEvent(e,
          start: start, end: start.add(const Duration(hours: 1)), isAllDay: false);
      final moved = (await d.listEvents(DateTime(2026), DateTime(2026, 2))).single;
      expect(moved.start, start);
      expect(moved.title, 'Dentist');
      await d.deleteEvent(moved);
      expect(server.calendar('home').events, isEmpty);
    });

    test('that does repeat still can not', () async {
      final (server, d, e) = await open(zoned('RRULE:FREQ=WEEKLY\r\n'));
      final start = DateTime(2026, 1, 6, 11);
      await expectLater(
          d.updateEvent(e, start: start, end: start.add(const Duration(hours: 1))),
          throwsA(isA<CalendarException>()));
      await expectLater(d.deleteEvent(e), throwsA(isA<CalendarException>()));
      expect(server.calendar('home').events, hasLength(1));
    });
  });
}
