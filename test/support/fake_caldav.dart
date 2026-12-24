// A CalDAV server (an iCloud-like one) for tests: discovery, REPORT, GET,
// PUT with If-None-Match / If-Match, DELETE, and the ways it can go wrong.
// Events are kept as iCalendar text per resource, so what the app wrote is
// what it reads back.

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// One calendar on the fake server.
class FakeDavCalendar {
  FakeDavCalendar(this.slug, this.name);
  final String slug, name;

  /// resource file name -> iCalendar text.
  final events = <String, String>{};

  /// What REPORT answers instead of a multistatus: (status, body). For
  /// example (200, an HTML page) or (404, empty).
  (int, String)? reportAnswer;
}

class FakeCalDav {
  FakeCalDav({List<FakeDavCalendar>? calendars})
      : calendars = calendars ??
            [FakeDavCalendar('home', 'Home'), FakeDavCalendar('work', 'Work')];

  final List<FakeDavCalendar> calendars;
  final host = 'caldav.icloud.example';

  /// Every request seen, "METHOD /path".
  final requests = <http.Request>[];

  /// Discovery (PROPFIND) answers with this instead (status, body).
  (int, String)? discoveryAnswer;

  /// Every request fails as if there were no connection.
  bool offline = false;

  /// The home answers a redirect to this address on every request.
  Uri? redirectTo;

  var _etag = 0;
  final _etags = <String, String>{};

  String get base => 'https://$host';

  /// Resources written by PUT, by "slug/name".
  final puts = <String>[];

  FakeDavCalendar calendar(String slug) => calendars.firstWhere((c) => c.slug == slug);

  late final client = MockClient((req) async {
    requests.add(req);
    if (offline) throw http.ClientException('Failed host lookup: ${req.url.host}', req.url);
    if (redirectTo != null && req.url.host == host) {
      return http.Response('', 301, headers: {'location': redirectTo!.toString()});
    }
    final path = req.url.path;
    if (req.method == 'PROPFIND') {
      final a = discoveryAnswer;
      if (a != null) return http.Response(a.$2, a.$1);
      if (path == '/dav/') {
        return http.Response(
            '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><c:calendar-home-set><d:href>/dav/cals/</d:href></c:calendar-home-set></d:prop></d:propstat></d:response></d:multistatus>',
            207);
      }
      if (path == '/dav/cals/') {
        return http.Response(
            '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/">'
            '${[for (final c in calendars) _calendarXml(c)].join()}</d:multistatus>',
            207);
      }
      return http.Response('', 404);
    }
    final m = RegExp(r'^/dav/cals/([^/]+)/(?:([^/]+))?$').firstMatch(path);
    final cal = m == null ? null : calendars.where((c) => c.slug == m.group(1)).firstOrNull;
    if (cal == null) return http.Response('', 404);
    final name = m!.group(2) == null ? null : Uri.decodeComponent(m.group(2)!);
    switch (req.method) {
      case 'REPORT':
        final a = cal.reportAnswer;
        if (a != null) return http.Response(a.$2, a.$1);
        return http.Response(
            '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">'
            '${[
              for (final e in cal.events.entries)
                '<d:response><d:href>/dav/cals/${cal.slug}/${Uri.encodeComponent(e.key)}</d:href><d:propstat><d:prop><c:calendar-data>${e.value.replaceAll('&', '&amp;').replaceAll('<', '&lt;')}</c:calendar-data></d:prop></d:propstat></d:response>',
            ].join()}</d:multistatus>',
            207);
      case 'GET':
        final e = name == null ? null : cal.events[name];
        if (e == null) return http.Response('', 404);
        return http.Response(e, 200, headers: {'etag': _etags['${cal.slug}/$name'] ?? '"0"'});
      case 'PUT':
        if (name == null) return http.Response('', 400);
        final exists = cal.events.containsKey(name);
        if (req.headers['If-None-Match'] == '*' && exists) {
          return http.Response('', 412);
        }
        final ifMatch = req.headers['If-Match'];
        if (ifMatch != null && (!exists || (_etags['${cal.slug}/$name'] ?? '"0"') != ifMatch)) {
          return http.Response('', 412);
        }
        cal.events[name] = req.body;
        _etags['${cal.slug}/$name'] = '"${++_etag}"';
        puts.add('${cal.slug}/$name');
        return http.Response('', exists ? 204 : 201);
      case 'DELETE':
        if (name == null || cal.events.remove(name) == null) return http.Response('', 404);
        return http.Response('', 204);
    }
    return http.Response('', 405);
  });

  static String _calendarXml(FakeDavCalendar c) =>
      '<d:response><d:href>/dav/cals/${c.slug}/</d:href><d:propstat><d:prop>'
      '<d:displayname>${c.name}</d:displayname>'
      '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype>'
      '<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>'
      '</d:prop></d:propstat></d:response>';

  /// An event as iCalendar text.
  static String ics(String uid, String title, DateTime startUtc, DateTime endUtc) {
    String f(DateTime t) =>
        '${t.year.toString().padLeft(4, '0')}${t.month.toString().padLeft(2, '0')}${t.day.toString().padLeft(2, '0')}'
        'T${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}00Z';
    return 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:$uid\r\n'
        'DTSTART:${f(startUtc)}\r\nDTEND:${f(endUtc)}\r\nSUMMARY:$title\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
  }
}
