import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/ical.dart';
import 'package:calendar_masha/calendar/models.dart';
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
}
