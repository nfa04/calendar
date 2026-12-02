import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

import 'calendar_provider.dart';
import 'ical.dart';
import 'models.dart';
import 'net_errors.dart';
import '../l10n.dart';

/// Where and how to reach a CalDAV server.
class CalDavConfig {
  const CalDavConfig(
      {required this.url, required this.username, required this.password});
  final String url, username, password;
}

/// CalDAV (RFC 4791) backend: Nextcloud, Radicale, Baikal, Fastmail, iCloud…
/// Uses HTTP Basic auth, so with providers that require it use an app
/// password. Event and calendar ids are `caldav:` + the absolute URL.
class CalDavProvider implements CalendarProvider, CalendarCreator {
  /// [accountId] tells accounts apart when there are several; null is the
  /// first account, which keeps the ids and settings it always had.
  CalDavProvider({http.Client? client, this.accountId})
      : _client = client ?? http.Client();

  /// The first account.
  static final CalDavProvider instance = CalDavProvider();

  final String? accountId;

  /// What this account's calendar and event ids start with.
  String get idPrefix => accountId == null ? 'caldav:' : 'caldav-$accountId:';

  /// Names this account in saved data (offline copy, outbox).
  String get sourceKey => accountId == null ? 'caldav' : 'caldav-$accountId';

  bool ownsId(String id) => id.startsWith(idPrefix);

  final http.Client _client;
  CalDavConfig? _config;
  List<CalendarInfo>? _calendars;
  DateTime? _calendarsAt;
  Uri? _home, _dataUrl;

  /// The calendar that holds the synchronised notebook (photos, handwriting…).
  /// It is never offered as a calendar to show events from.
  static const dataCalendarName = 'Notebook data';

  CalDavConfig? get config => _config;
  bool get configured => _config != null;

  // --- Settings storage ------------------------------------------------------
  // Kept in SharedPreferences (plain text in the app's private storage).

  String get _sfx => accountId == null ? '' : '_$accountId';
  String get _kUrl => 'caldav_url$_sfx';
  String get _kUser => 'caldav_user$_sfx';
  String get _kPass => 'caldav_pass$_sfx';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final url = p.getString(_kUrl);
    _config = url == null || url.isEmpty
        ? null
        : CalDavConfig(
            url: url,
            username: p.getString(_kUser) ?? '',
            password: p.getString(_kPass) ?? '');
    _calendars = null;
  }

  /// Saves the account (or removes it with null).
  Future<void> save(CalDavConfig? c) async {
    final p = await SharedPreferences.getInstance();
    if (c == null) {
      await p.remove(_kUrl);
      await p.remove(_kUser);
      await p.remove(_kPass);
    } else {
      await p.setString(_kUrl, c.url);
      await p.setString(_kUser, c.username);
      await p.setString(_kPass, c.password);
    }
    _config = c;
    _calendars = null;
    _home = _dataUrl = null;
  }

  /// Connects with [c] and returns the calendars found; throws
  /// [CalendarException] with a readable reason on failure.
  Future<List<CalendarInfo>> test(CalDavConfig c) => _discover(c);

  // --- CalendarProvider ------------------------------------------------------

  @override
  bool get isAvailable => configured;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => configured;
  @override
  Future<bool> requestAccess() async => configured;

  @override
  bool get canCreateCalendars => configured;

  @override
  Future<String> createCalendar({required String name, String? colorHex}) async {
    final c = _need();
    if (_home == null) await _discover(c);
    final home = _home!;
    final id = _random();
    final url = home.resolve('$id/');
    final r = await _send(c, 'MKCALENDAR', url, body: '''<?xml version="1.0" encoding="utf-8"?>
<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:set><d:prop>
<d:displayname>${_escape(name)}</d:displayname>
${colorHex == null ? '' : '<a:calendar-color>${_escape(colorHex)}</a:calendar-color>'}
<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>
</d:prop></d:set></c:mkcalendar>''');
    _check(r, 'create the calendar');
    _calendars = null;
    return '$idPrefix${url.toString()}';
  }

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    final c = _need();
    final cached = _calendars;
    if (cached != null &&
        DateTime.now().difference(_calendarsAt!) < const Duration(minutes: 10)) {
      return cached;
    }
    final found = await _discover(c);
    _calendars = found;
    _calendarsAt = DateTime.now();
    return found;
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    final c = _need();
    final calendars = await listCalendars();
    final lists = await Future.wait([
      for (final cal in calendars) _eventsIn(c, cal, start, end),
    ]);
    return [for (final l in lists) ...l];
  }

  Future<List<CalendarEvent>> _eventsIn(
      CalDavConfig c, CalendarInfo cal, DateTime start, DateTime end) async {
    final href = cal.id.substring(idPrefix.length);
    String body(bool expand) => '''<?xml version="1.0" encoding="utf-8"?>
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><d:getetag/><c:calendar-data>${expand ? '<c:expand start="${formatUtc(start)}" end="${formatUtc(end)}"/>' : ''}</c:calendar-data></d:prop>
  <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
    <c:time-range start="${formatUtc(start)}" end="${formatUtc(end)}"/>
  </c:comp-filter></c:comp-filter></c:filter>
</c:calendar-query>''';
    try {
      var r = await _send(c, 'REPORT', Uri.parse(href),
          depth: '1', body: body(true));
      // Servers without expand support: ask for the raw events instead.
      if (r.statusCode >= 400 && r.statusCode != 401 && r.statusCode != 403) {
        r = await _send(c, 'REPORT', Uri.parse(href),
            depth: '1', body: body(false));
      }
      // A failing server must not look like an empty calendar: that would
      // replace the saved copy with nothing.
      if (r.statusCode >= 500 || {401, 403, 429}.contains(r.statusCode)) {
        _check(r, 'read the calendar');
      }
      if (r.statusCode != 207) return const [];
      final out = <CalendarEvent>[];
      for (final resp in _responses(r.body)) {
        final data = _text(resp, 'calendar-data');
        if (data == null) continue;
        final resHref = _text(resp, 'href');
        if (resHref == null) continue;
        final id = idPrefix + Uri.parse(href).resolve(resHref).toString();
        out.addAll(parseEvents(data, id: id, calendarId: cal.id));
      }
      return out;
    } on CalendarException {
      rethrow;
    } catch (e) {
      debugPrint('CalDAV: could not read ${cal.name}: $e');
      return const [];
    }
  }

  @override
  Future<String> createEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool isAllDay = false,
    String? description,
    String? location,
    String? calendarId,
    List<Attendee> attendees = const [],
    EventExtras extras = const EventExtras(),
  }) async {
    final c = _need();
    final calendars = await listCalendars();
    final cal = calendars.firstWhere(
      (x) => x.id == calendarId,
      orElse: () => calendars.firstWhere((x) => !x.readOnly,
          orElse: () => throw const CalendarException(
              'No writable CalDAV calendar was found.')),
    );
    final uid = '${_random()}@org.nfa04.calendar';
    final base = Uri.parse(cal.id.substring(idPrefix.length));
    final url = base.resolve('${base.path.endsWith('/') ? '' : '${base.pathSegments.last}/'}$uid.ics');
    final r = await _send(c, 'PUT', url,
        headers: {'Content-Type': 'text/calendar; charset=utf-8', 'If-None-Match': '*'},
        body: buildEvent(
            uid: uid,
            title: title,
            start: start,
            end: end,
            isAllDay: isAllDay,
            description: description,
            location: location,
            attendees: attendees,
            extras: extras));
    _check(r, 'create the event');
    return idPrefix + url.toString();
  }

  @override
  Future<void> updateEvent(
    CalendarEvent event, {
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
  }) async {
    final c = _need();
    final url = Uri.parse(event.id.substring(idPrefix.length));
    final got = await _send(c, 'GET', url);
    _check(got, 'read the event');
    final updated = applyEdits(utf8.decode(got.bodyBytes),
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        attendees: attendees,
        extras: extras);
    final etag = got.headers['etag'];
    final r = await _send(c, 'PUT', url,
        headers: {
          'Content-Type': 'text/calendar; charset=utf-8',
          'If-Match': ?etag,
        },
        body: updated);
    if (r.statusCode == 412) {
      throw const CalendarException(
          'The event was changed elsewhere. Reload and try again.');
    }
    _check(r, 'save the event');
  }

  /// The series' rule and alarms are in the stored document, while a listed
  /// occurrence (expanded by the server) has neither.
  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    final c = _need();
    final got = await _send(c, 'GET', Uri.parse(event.id.substring(idPrefix.length)));
    _check(got, 'read the event');
    final main = mainEvent(utf8.decode(got.bodyBytes), id: event.id, calendarId: event.calendarId);
    if (main == null) return event;
    return event.copyWith(
        extras: main.extras,
        recurring: event.recurring || main.recurring);
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    final c = _need();
    final url = Uri.parse(event.id.substring(idPrefix.length));
    final got = await _send(c, 'GET', url);
    _check(got, 'read the event');
    if (isRecurring(utf8.decode(got.bodyBytes))) {
      throw const CalendarException(
          "Deleting a repeating event isn't supported here; it would remove every occurrence.");
    }
    final r = await _send(c, 'DELETE', url);
    if (r.statusCode != 404) _check(r, 'delete the event');
  }

  // --- Raw access for the notebook sync ----------------------------------------

  /// A request to the configured server, with credentials and redirects
  /// handled.
  Future<http.Response> raw(String method, Uri url,
          {String? depth, String? body, Map<String, String> headers = const {}}) =>
      _send(_need(), method, url, depth: depth, body: body, headers: headers);

  /// People from the server's address books (CardDAV), best effort: empty
  /// when the server has none. Assumes CardDAV lives on the same server.
  Future<List<({String? name, List<String> emails})>> contacts() async {
    final c = _need();
    const ns = 'xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"';
    Future<XmlElement?> props(Uri url, String body) async {
      final r = await _send(c, 'PROPFIND', url, depth: '0', body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind $ns><d:prop>$body</d:prop></d:propfind>''');
      if (r.statusCode != 207) return null;
      final rs = _responses(r.body);
      return rs.isEmpty ? null : rs.first;
    }

    const both = '<d:current-user-principal/><card:addressbook-home-set/>';
    var base = Uri.parse(c.url.trim());
    var first = await props(base, both);
    var homeHref = first == null ? null : _nested(first, 'addressbook-home-set');
    var principal = first == null ? null : _nested(first, 'current-user-principal');
    if (homeHref == null && principal == null) {
      base = base.replace(path: '/.well-known/carddav', query: '');
      first = await props(base, both);
      homeHref = first == null ? null : _nested(first, 'addressbook-home-set');
      principal = first == null ? null : _nested(first, 'current-user-principal');
    }
    if (homeHref == null && principal != null) {
      base = base.resolve(principal);
      final pr = await props(base, '<card:addressbook-home-set/>');
      homeHref = pr == null ? null : _nested(pr, 'addressbook-home-set');
    }
    if (homeHref == null) return const [];
    final home = base.resolve(homeHref);

    final list = await _send(c, 'PROPFIND', home, depth: '1', body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind $ns><d:prop><d:resourcetype/></d:prop></d:propfind>''');
    if (list.statusCode != 207) return const [];
    final books = [
      for (final r in _responses(list.body))
        if (r.descendants
            .whereType<XmlElement>()
            .any((x) => x.name.local == 'addressbook'))
          home.resolve(_text(r, 'href') ?? ''),
    ];

    final out = <({String? name, List<String> emails})>[];
    for (final book in books) {
      final r = await _send(c, 'REPORT', book, depth: '1', body: '''<?xml version="1.0" encoding="utf-8"?>
<card:addressbook-query $ns><d:prop><card:address-data><card:prop name="FN"/><card:prop name="EMAIL"/></card:address-data></d:prop></card:addressbook-query>''');
      if (r.statusCode != 207) continue;
      for (final resp in _responses(r.body)) {
        final card = _text(resp, 'address-data');
        if (card == null) continue;
        String? name;
        final emails = <String>[];
        for (final line in card.replaceAll(RegExp(r'\r?\n[ \t]'), '').split(RegExp(r'\r?\n'))) {
          final colon = line.indexOf(':');
          if (colon < 0) continue;
          var key = line.substring(0, colon).split(';').first.toUpperCase();
          key = key.substring(key.lastIndexOf('.') + 1); // "item1.EMAIL"
          final value = line.substring(colon + 1).trim().replaceAllMapped(
              RegExp(r'\\([,;nN\\])'),
              (m) => m[1]!.toLowerCase() == 'n' ? ' ' : m[1]!);
          if (key == 'FN' && value.isNotEmpty) name = value;
          if (key == 'EMAIL' && value.contains('@')) emails.add(value);
        }
        if (name != null || emails.isNotEmpty) out.add((name: name, emails: emails));
      }
    }
    return out;
  }

  /// The collection holding the notebook, created on first use. It is a
  /// calendar for journal entries only, so events never show up in it.
  Future<Uri> dataCollection() async {
    final known = _dataUrl;
    if (known != null) return known;
    final c = _need();
    if (_home == null) await _discover(c);
    final home = _home!;
    final r = await _send(c, 'PROPFIND', home, depth: '1', body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/></d:prop></d:propfind>''');
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const CalendarException('Wrong username or password.');
    }
    for (final resp in _responses(r.body)) {
      if (_isCalendar(resp) && _text(resp, 'displayname') == dataCalendarName) {
        final href = _text(resp, 'href');
        if (href != null) return _dataUrl = home.resolve(href);
      }
    }
    final url = home.resolve('notebook-data/');
    final made = await _send(c, 'MKCALENDAR', url, body: '''<?xml version="1.0" encoding="utf-8"?>
<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop>
<d:displayname>$dataCalendarName</d:displayname>
<c:supported-calendar-component-set><c:comp name="VJOURNAL"/></c:supported-calendar-component-set>
</d:prop></d:set></c:mkcalendar>''');
    // 405: it exists already under that address.
    if (made.statusCode != 405) _check(made, 'create the notebook calendar');
    return _dataUrl = url;
  }

  /// Every resource in [collection] with its ETag.
  Future<Map<Uri, String>> etagsIn(Uri collection) async {
    final r = await _send(_need(), 'PROPFIND', collection, depth: '1', body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>''');
    if (r.statusCode != 207) _check(r, 'list the notebook');
    return {
      for (final resp in _responses(r.body))
        if (_text(resp, 'href') != null && _text(resp, 'getetag') != null)
          collection.resolve(_text(resp, 'href')!): _text(resp, 'getetag')!,
    };
  }

  // --- Discovery -------------------------------------------------------------

  Future<List<CalendarInfo>> _discover(CalDavConfig c) async {
    var start = Uri.tryParse(c.url.trim());
    if (start == null || !start.hasScheme || start.host.isEmpty) {
      throw const CalendarException('Enter the full server address, https://…');
    }

    Future<XmlElement?> props(Uri url, String depth, String body) async {
      final r = await _send(c, 'PROPFIND', url, depth: depth, body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:prop>$body</d:prop></d:propfind>''');
      if (r.statusCode == 401 || r.statusCode == 403) {
        throw const CalendarException('Wrong username or password.');
      }
      if (r.statusCode != 207) return null;
      final rs = _responses(r.body);
      return rs.isEmpty ? null : rs.first;
    }

    // 1. The address may already be a calendar, a calendar home, or a user's
    //    principal; ask it for everything useful at once.
    var first = await props(start, '0',
        '<d:resourcetype/><d:current-user-principal/><c:calendar-home-set/>');
    if (first == null) {
      // Common entry point when only the host is known.
      final wk = start.replace(path: '/.well-known/caldav', query: '');
      first = await props(wk, '0',
          '<d:resourcetype/><d:current-user-principal/><c:calendar-home-set/>');
      if (first != null) start = wk;
    }
    if (first == null) {
      throw const CalendarException(
          'The server did not answer like a CalDAV server. Check the address.');
    }
    if (_isCalendar(first)) {
      _home = start.resolve(start.path.endsWith('/') ? '..' : '.');
      return [_info(first, start)].whereType<CalendarInfo>().toList();
    }

    Uri home;
    final homeHref = _nested(first, 'calendar-home-set');
    if (homeHref != null) {
      home = start.resolve(homeHref);
    } else {
      final principal = _nested(first, 'current-user-principal');
      if (principal == null) {
        home = start; // treat the address itself as the calendar home
      } else {
        final p = start.resolve(principal);
        final pr = await props(p, '0', '<c:calendar-home-set/>');
        final h = pr == null ? null : _nested(pr, 'calendar-home-set');
        home = h == null ? p : p.resolve(h);
      }
    }

    _home = home;

    // 2. The calendars in the home.
    final r = await _send(c, 'PROPFIND', home, depth: '1', body: '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:prop>
<d:resourcetype/><d:displayname/><a:calendar-color/><c:supported-calendar-component-set/><d:current-user-privilege-set/>
</d:prop></d:propfind>''');
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const CalendarException('Wrong username or password.');
    }
    if (r.statusCode != 207) {
      throw CalendarException(tr('The server refused the request ({code}).', {'code': r.statusCode}));
    }
    final found = [
      for (final resp in _responses(r.body))
        if (_isCalendar(resp)) _info(resp, home),
    ].whereType<CalendarInfo>().toList();
    if (found.isEmpty) {
      throw const CalendarException('No calendars were found on this account.');
    }
    return found;
  }

  bool _isCalendar(XmlElement resp) {
    final rt = resp.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'resourcetype')
        .firstOrNull;
    return rt != null &&
        rt.children.whereType<XmlElement>().any((e) => e.name.local == 'calendar');
  }

  CalendarInfo? _info(XmlElement resp, Uri base) {
    final comps = resp.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'comp')
        .map((e) => e.getAttribute('name')?.toUpperCase())
        .toList();
    if (comps.isNotEmpty && !comps.contains('VEVENT')) return null; // tasks only
    if (_text(resp, 'displayname') == dataCalendarName) return null;
    final href = _text(resp, 'href');
    if (href == null) return null;
    final url = base.resolve(href).toString();
    final privileges = resp.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'current-user-privilege-set')
        .firstOrNull
        ?.descendants
        .whereType<XmlElement>()
        .map((e) => e.name.local)
        .toSet();
    final canWrite = privileges == null ||
        privileges.any((p) => const {'write', 'write-content', 'all', 'bind'}.contains(p));
    final color = _text(resp, 'calendar-color');
    return CalendarInfo(
      id: idPrefix + url,
      name: _text(resp, 'displayname') ??
          Uri.parse(url).pathSegments.where((s) => s.isNotEmpty).lastOrNull ??
          'Calendar',
      colorHex: color == null || color.length < 7 ? null : color.substring(0, 7),
      accountName: _config?.username.isNotEmpty == true
          ? _config!.username
          : Uri.parse(url).host,
      readOnly: !canWrite,
    );
  }

  // --- HTTP / XML helpers ----------------------------------------------------

  CalDavConfig _need() =>
      _config ?? (throw const CalendarException('No CalDAV account is set up.'));

  Future<http.Response> _send(
    CalDavConfig c,
    String method,
    Uri url, {
    String? depth,
    String? body,
    Map<String, String> headers = const {},
  }) async {
    var target = url;
    for (var hop = 0; hop < 5; hop++) {
      final req = http.Request(method, target)..followRedirects = false;
      req.headers.addAll({
        'Authorization':
            'Basic ${base64.encode(utf8.encode('${c.username}:${c.password}'))}',
        if (body != null && !headers.containsKey('Content-Type'))
          'Content-Type': 'application/xml; charset=utf-8',
        'Depth': ?depth,
        ...headers,
      });
      if (body != null) req.body = body;
      final http.Response r;
      try {
        // The whole answer, body included: a connection that stalls halfway
        // (after the computer slept, say) must not leave the read hanging.
        r = await _client
            .send(req)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 30));
      } on CalendarException {
        rethrow;
      } on TimeoutException {
        throw CalendarException(
            tr('The calendar server did not answer in time.'),
            offline: true);
      } catch (e) {
        throw CalendarException(
            tr('Could not reach the server: {error}', {'error': describeFailure(e)}),
            offline: true,
            noConnection: isNoConnection(e));
      }
      if ({301, 302, 307, 308}.contains(r.statusCode) &&
          r.headers['location'] != null) {
        target = target.resolve(r.headers['location']!);
        continue;
      }
      return r;
    }
    throw const CalendarException('Too many redirects.');
  }

  void _check(http.Response r, String what) {
    if (r.statusCode >= 200 && r.statusCode < 300) return;
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw CalendarException(
          tr('Not allowed to {what} ({code}). Is the calendar read-only?', {'what': tr(what), 'code': r.statusCode}));
    }
    // Overloaded or down: worth trying again later, not a refusal.
    throw CalendarException(
        tr('Could not {what} (server said {code}).', {'what': tr(what), 'code': r.statusCode}),
        offline: r.statusCode == 429 || r.statusCode >= 500);
  }

  List<XmlElement> _responses(String body) {
    try {
      return XmlDocument.parse(body)
          .descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'response')
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Text of the first descendant called [name].
  String? _text(XmlElement e, String name) {
    final found =
        e.descendants.whereType<XmlElement>().where((x) => x.name.local == name);
    if (found.isEmpty) return null;
    final t = found.first.innerText.trim();
    return t.isEmpty ? null : t;
  }

  /// The href inside the first descendant called [name].
  String? _nested(XmlElement e, String name) {
    final outer =
        e.descendants.whereType<XmlElement>().where((x) => x.name.local == name);
    if (outer.isEmpty) return null;
    final h = outer.first.descendants
        .whereType<XmlElement>()
        .where((x) => x.name.local == 'href');
    return h.isEmpty ? null : h.first.innerText.trim();
  }

  static String _random() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}
