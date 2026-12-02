// A stateful, in-memory Google Calendar (and OAuth token endpoint) for tests.
// Only the network is faked: the app's real GoogleCalendarProvider talks to it
// through `client`, on the exact endpoints and JSON it uses in
// lib/calendar/google_calendar_provider.dart.
//
// It keeps real state (calendars, events, repeating series with changed or
// cancelled occurrences, token expiry) and can misbehave on command: see
// [Fault] and [FakeGoogle.inject].
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// What can go wrong with a request.
enum Fault {
  /// The connection is open but no answer ever starts (the Mac slept).
  stallBeforeHeaders,

  /// Headers arrive, the body stops halfway and never ends.
  stallMidBody,

  /// The kept-alive connection died: the request fails at once.
  reset,

  /// No network at all (what the app calls "no connection").
  offline,
  http401,
  invalidGrant, // token endpoint only
  http403, // quota / rate limit
  http429,
  http500,

  /// A Wi-Fi login page instead of Google's answer (status 200).
  html,

  /// Status 200 but a JSON body cut off in the middle.
  truncatedJson,

  /// Writes only: Google does the change, the answer is lost (the
  /// connection dies, the Mac sleeps). The app cannot tell it worked.
  lostAnswer,
}

/// Which requests a fault hits.
enum Target {
  /// Everything, the token endpoint included.
  all,

  /// GETs of calendar list, events and settings.
  reads,

  /// GET events only.
  events,

  /// GET calendarList only.
  calendarList,

  /// POST / PATCH / DELETE on events.
  writes,

  /// The OAuth token endpoint.
  token,
}

class _Injected {
  _Injected(this.fault, this.target, this.remaining, this.calendar, this.laterPages);
  final bool laterPages; // only requests for the second page and on
  final Fault fault;
  final Target target;
  int? remaining; // null: until cleared
  final String? calendar; // only events of this calendar id
}

/// One answer the fake gave, for tests that check what happened.
class Answer {
  Answer(this.key, this.fault, this.status);

  /// For example "GET events/(calendar)", "GET /users/me/calendarList", "token".
  final String key;
  final Fault? fault;
  final int status;
  bool get faulted => fault != null;
  @override
  String toString() => '$key ${fault?.name ?? status}';
}

/// A calendar the fake account has.
class FakeCalendar {
  FakeCalendar(this.id, this.summary, {this.role = 'owner', this.primary = false});
  final String id, summary;

  /// Google's `primary` flag: her own calendar.
  final bool primary;
  String role;
  bool deleted = false;
}

/// An event as the server holds it, in the app's terms, for checking.
class ServerEvent {
  ServerEvent(this.calendar, this.id, this.title, this.start, this.end, this.allDay);
  final String calendar, id, title;
  final DateTime start, end; // local
  final bool allDay;

  /// Same on the page: what a person would see.
  String get key => '$title|${start.toIso8601String()}|${end.toIso8601String()}';
  @override
  String toString() => key;
}

class FakeGoogle {
  FakeGoogle({List<FakeCalendar>? calendars})
      : calendars = calendars ??
            [
              FakeCalendar('me@x.com', 'Me', primary: true),
              FakeCalendar('work@x.com', 'Work'),
              FakeCalendar('holidays@group.v.calendar.google.com', 'Holidays', role: 'reader'),
            ] {
    for (final c in this.calendars) {
      _events[c.id] = {};
    }
  }

  final List<FakeCalendar> calendars;
  final _events = <String, Map<String, Map<String, Object?>>>{};
  final _overrides = <String, Map<String, Map<String, Object?>>>{}; // cal -> instance id -> patch
  final _deletedIds = <String>{};
  var _n = 0;

  /// Page sizes (events are paged at the smaller of this and `maxResults`).
  int eventPageSize = 250;
  int calendarPageSize = 100;

  /// Cancelled events come back in listings (Google does that with
  /// showDeleted=true; a buggy proxy might do it always).
  bool leakCancelled = false;

  // --- Slow to catch up, and slow to answer ---------------------------------

  /// After a change, the next [lagRequests] event-list requests still answer
  /// with the state from before it (Google, and iCloud especially, can take
  /// seconds to show what was just written). 0: always up to date.
  int lagRequests = 0;

  Map<String, Object?>? _stale; // deep copy of the state before the lagging change
  int _staleLeft = 0;

  /// How many list requests were answered from the old state, in all.
  int staleServed = 0;

  void _beforeWrite() {
    if (lagRequests <= 0 || _staleLeft > 0) return;
    _stale = jsonDecode(jsonEncode({'e': _events, 'o': _overrides})) as Map<String, Object?>;
    _staleLeft = lagRequests;
  }

  /// Google has caught up: nothing is old any more.
  void endLag() {
    lagRequests = 0;
    _staleLeft = 0;
    _stale = null;
  }

  final _pageLag = <String, bool>{};
  int _held = 0;
  Completer<void>? _gate;

  /// The next [n] event-list requests are answered with the state at the time
  /// they arrived, but only reach the app when the returned function is called
  /// (a slow answer that overtakes, or is overtaken by, later ones).
  void Function() holdNextEventReads([int n = 1]) {
    final gate = _gate = Completer<void>();
    _held = n;
    return () {
      if (!gate.isCompleted) gate.complete();
    };
  }

  // --- Tokens ------------------------------------------------------------

  var _tokenSerial = 0;
  final _validTokens = <String>{};

  /// What `expires_in` the token endpoint says.
  int expiresIn = 3600;

  /// The refresh token the token endpoint accepts.
  String refreshToken = 'rt';

  /// Every access token handed out so far stops working (they expire, or
  /// the account's session was reset). The app must refresh and carry on.
  void expireTokens() => _validTokens.clear();

  int get tokensIssued => _tokenSerial;

  // --- Faults ------------------------------------------------------------

  final _faults = <_Injected>[];

  /// Makes matching requests fail with [fault]: for the next [times]
  /// requests, or until [clearFaults] when null. Only events of [calendar]
  /// when given; with [laterPages] only the requests for page 2 and on.
  void inject(Fault fault,
      {Target on = Target.reads, int? times, String? calendar, bool laterPages = false}) {
    _faults.add(_Injected(fault, on, times, calendar, laterPages));
  }

  void clearFaults() => _faults.clear();
  bool get hasFaults => _faults.isNotEmpty;

  // --- Log ---------------------------------------------------------------

  final answers = <Answer>[];
  final writes = <String>[]; // "POST title" / "PATCH id" / "DELETE id"

  /// A mark in [answers] to ask about later with [since].
  int mark() => answers.length;

  /// The last answer to each kind of request since [mark].
  Map<String, Answer> since(int mark) {
    final out = <String, Answer>{};
    for (final a in answers.skip(mark)) {
      out[a.key] = a;
    }
    return out;
  }

  // --- The phone (changing the server directly) ----------------------------

  Map<String, Object?> _timed(DateTime start, DateTime end, bool allDay) => allDay
      ? {
          'start': {'date': _date(start)},
          'end': {'date': _date(end)},
        }
      : {
          'start': {'dateTime': start.toUtc().toIso8601String()},
          'end': {'dateTime': end.toUtc().toIso8601String()},
        };

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Adds an event as another device would. Returns its id.
  String add(String title, DateTime start, DateTime end,
      {String calendar = 'me@x.com',
      bool allDay = false,
      String? rrule,
      Map<String, Object?> extra = const {}}) {
    _beforeWrite();
    final id = 'p${++_n}';
    _events[calendar]![id] = {
      'id': id,
      'status': 'confirmed',
      'summary': title,
      ..._timed(start, end, allDay),
      'recurrence': ?(rrule == null ? null : ['RRULE:$rrule']),
      ...extra,
    };
    return id;
  }

  /// Raw event JSON, for shapes the app has to survive.
  String addRaw(Map<String, Object?> json, {String calendar = 'me@x.com'}) {
    final id = (json['id'] as String?) ?? 'r${++_n}';
    _events[calendar]![id] = {...json, 'id': id};
    return id;
  }

  // Unusual events Google really sends.
  String addNoTitle(DateTime start, DateTime end, {String calendar = 'me@x.com'}) =>
      addRaw({'status': 'confirmed', ..._timed(start, end, false)}, calendar: calendar);

  String addAttendeesWithoutEmail(String title, DateTime start, DateTime end,
          {String calendar = 'me@x.com'}) =>
      addRaw({
        'summary': title,
        ..._timed(start, end, false),
        'attendees': [
          {'displayName': 'No Email'},
          {'email': 'a@x.com', 'self': true},
          {'email': 'room@x.com', 'resource': true},
          {'email': 'b@x.com', 'displayName': 'B'},
        ],
      }, calendar: calendar);

  String addOddDate(String title, {String calendar = 'me@x.com', String text = 'not a date'}) =>
      addRaw({
        'summary': title,
        'start': {'dateTime': text},
        'end': {'dateTime': text},
      }, calendar: calendar);

  String addOutOfOffice(String title, DateTime start, DateTime end,
          {String calendar = 'me@x.com'}) =>
      addRaw({
        'summary': title,
        'eventType': 'outOfOffice',
        'transparency': 'opaque',
        ..._timed(start, end, false),
      }, calendar: calendar);

  String addBirthday(String title, DateTime day, {String calendar = 'me@x.com'}) => addRaw({
        'summary': title,
        'eventType': 'birthday',
        'recurrence': ['RRULE:FREQ=YEARLY;COUNT=3'],
        ..._timed(day, DateTime(day.year, day.month, day.day + 1), true),
      }, calendar: calendar);

  /// An all-day event over several weeks ([days] days from [from]).
  String addLongAllDay(String title, DateTime from, int days,
          {String calendar = 'me@x.com'}) =>
      add(title, from, DateTime(from.year, from.month, from.day + days),
          calendar: calendar, allDay: true);

  /// Marks an event cancelled the way Google leaves it in a listing.
  void cancel(String id, {String? calendar}) {
    _beforeWrite();
    final e = _find(id, calendar);
    if (e != null) e['status'] = 'cancelled';
  }

  /// Changes an event as the phone would. Null fields stay.
  bool change(String id, {String? title, DateTime? start, DateTime? end, bool? allDay}) {
    final cal = _calOf(id);
    if (cal == null) return false;
    final e = _events[cal]![id];
    if (e == null) return false;
    _beforeWrite();
    if (title != null) e['summary'] = title;
    if (start != null || end != null || allDay != null) {
      final oldAll = (e['start'] as Map)['date'] != null;
      final s = start ?? _parse(e['start'] as Map, oldAll) ?? DateTime.now();
      final en = end ?? _parse(e['end'] as Map, oldAll) ?? s;
      e.addAll(_timed(s, en, allDay ?? oldAll));
    }
    return true;
  }

  /// Deletes an event (or one occurrence) as the phone would.
  bool remove(String id) {
    final cal = _calOf(id);
    if (cal == null) return false;
    _beforeWrite();
    _deleteOn(cal, id);
    return true;
  }

  String? _calOf(String id) {
    for (final c in _events.keys) {
      if (_events[c]!.containsKey(id) || _masterOf(c, id) != null) return c;
    }
    return null;
  }

  // --- What the server holds ---------------------------------------------------

  static DateTime? _parse(Map x, bool allDay) {
    final v = (x['dateTime'] ?? x['date']);
    if (v is! String) return null;
    final d = DateTime.tryParse(v);
    if (d == null) return null;
    return allDay ? d : d.toLocal();
  }

  /// Every event in [from, to) that a correct reader shows: repeats expanded,
  /// cancelled and undated ones left out.
  List<ServerEvent> visible(DateTime from, DateTime to, {Set<String>? calendars}) {
    final out = <ServerEvent>[];
    for (final c in this.calendars) {
      if (c.deleted) continue;
      if (calendars != null && !calendars.contains(c.id)) continue;
      for (final e in _expanded(c.id)) {
        if (e['status'] == 'cancelled') continue;
        final s = e['start'], en = e['end'];
        if (s is! Map || en is! Map) continue;
        final allDay = s['date'] != null;
        final a = _parse(s, allDay), b = _parse(en, allDay);
        if (a == null || b == null) continue;
        if (a.isBefore(to) && b.isAfter(from)) {
          out.add(ServerEvent(c.id, e['id'] as String, (e['summary'] as String?) ?? '', a, b, allDay));
        }
      }
    }
    return out;
  }

  /// Everything created through the API (POSTs), by title.
  List<ServerEvent> byTitle(String title) => [
        for (final c in calendars)
          for (final e in _expanded(c.id))
            if (e['status'] != 'cancelled' && e['summary'] == title)
              ServerEvent(
                  c.id,
                  e['id'] as String,
                  title,
                  _parse(e['start'] as Map, (e['start'] as Map)['date'] != null) ?? DateTime(0),
                  _parse(e['end'] as Map, (e['start'] as Map)['date'] != null) ?? DateTime(0),
                  (e['start'] as Map)['date'] != null),
      ];

  int get eventCount => [for (final m in _events.values) ...m.values]
      .where((e) => e['status'] != 'cancelled')
      .length;

  // --- Repeats ---------------------------------------------------------------------

  Map<String, Object?>? _masterOf(String cal, String instanceId) {
    final i = instanceId.lastIndexOf('_');
    if (i < 0) return null;
    final m = _events[cal]![instanceId.substring(0, i)];
    return m != null && m['recurrence'] != null ? m : null;
  }

  /// The events as listed with singleEvents=true.
  List<Map<String, Object?>> _expanded(String cal, {Map<String, Object?>? old}) {
    final out = <Map<String, Object?>>[];
    final events = old == null
        ? _events[cal]!
        : ((old['e'] as Map)[cal] as Map).cast<String, Map<String, Object?>>();
    final overrides = old == null
        ? _overrides[cal]
        : ((old['o'] as Map)[cal] as Map?)?.cast<String, Map<String, Object?>>();
    for (final m in events.values) {
      final rec = m['recurrence'];
      if (rec is! List) {
        out.add(m);
        continue;
      }
      final rule = rec.cast<String>().firstWhere((r) => r.startsWith('RRULE:'), orElse: () => '');
      final parts = {
        for (final p in rule.replaceFirst('RRULE:', '').split(';'))
          if (p.contains('=')) p.split('=')[0]: p.split('=')[1],
      };
      final count = int.tryParse(parts['COUNT'] ?? '') ?? 5;
      final step = switch (parts['FREQ']) {
        'DAILY' => const Duration(days: 1),
        'WEEKLY' => const Duration(days: 7),
        _ => const Duration(days: 365),
      };
      final s = m['start'] as Map, e = m['end'] as Map;
      final allDay = s['date'] != null;
      final a = _parse(s, allDay), b = _parse(e, allDay);
      if (a == null || b == null) continue;
      for (var i = 0; i < count; i++) {
        // Calendar days, not 24-hour steps, so a time keeps its hour over a
        // daylight-saving change.
        DateTime shift(DateTime d) => step.inDays >= 365
            ? DateTime(d.year + i, d.month, d.day, d.hour, d.minute)
            : DateTime(d.year, d.month, d.day + step.inDays * i, d.hour, d.minute);
        final id = '${m['id']}_$i';
        final inst = <String, Object?>{
          ...m,
          'id': id,
          'recurringEventId': m['id'],
          ..._timed(shift(a), shift(b), allDay),
        }..remove('recurrence');
        inst.addAll(overrides?[id] ?? const {});
        out.add(inst);
      }
    }
    return out;
  }

  Map<String, Object?>? _find(String id, String? cal) {
    for (final c in cal != null ? [cal] : _events.keys) {
      final direct = _events[c]?[id];
      if (direct != null) return direct;
    }
    return null;
  }

  // --- HTTP ----------------------------------------------------------------------------

  /// What the app's HTTP client talks to.
  late final http.Client client = MockClient.streaming(_handle);

  static http.StreamedResponse _json(Object o, [int status = 200]) =>
      http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(o))), status,
          headers: {'content-type': 'application/json'});

  static http.StreamedResponse _error(int status, String message) =>
      _json({'error': {'code': status, 'message': message}}, status);

  Fault? _faultFor(Target kind, {String? calendar, bool firstPage = true}) {
    for (final f in _faults) {
      final hit = switch (f.target) {
        Target.all => true,
        Target.reads => kind == Target.events || kind == Target.calendarList || kind == Target.reads,
        Target.events => kind == Target.events,
        Target.calendarList => kind == Target.calendarList,
        Target.writes => kind == Target.writes,
        Target.token => kind == Target.token,
      };
      if (!hit) continue;
      if (f.calendar != null && f.calendar != calendar) continue;
      if (f.laterPages && firstPage) continue;
      if (f.fault == Fault.invalidGrant && kind != Target.token) continue;
      final left = f.remaining;
      if (left != null) {
        f.remaining = left - 1;
        if (left - 1 <= 0) _faults.remove(f);
      }
      return f.fault;
    }
    return null;
  }

  /// A faulty answer, or null to answer properly.
  Future<http.StreamedResponse> _faulty(Fault f, Uri url) async {
    switch (f) {
      case Fault.stallBeforeHeaders:
        return Completer<http.StreamedResponse>().future;
      case Fault.stallMidBody:
        return http.StreamedResponse(() async* {
          yield utf8.encode('{"items": [{"id": "x", "summ');
          await Completer<void>().future;
        }(), 200, headers: {'content-type': 'application/json'});
      case Fault.reset:
        throw http.ClientException('Connection reset by peer', url);
      case Fault.offline:
        throw http.ClientException('Failed host lookup: ${url.host}', url);
      case Fault.http401:
        return _error(401, 'Invalid Credentials');
      case Fault.invalidGrant:
        return _json({
          'error': 'invalid_grant',
          'error_description': 'Token has been expired or revoked.',
        }, 400);
      case Fault.http403:
        // As Google sends it: the reason says "too much just now".
        return _json({
          'error': {
            'code': 403,
            'message': 'Rate Limit Exceeded',
            'errors': [
              {'domain': 'usageLimits', 'reason': 'rateLimitExceeded', 'message': 'Rate Limit Exceeded'},
            ],
          },
        }, 403);
      case Fault.http429:
        return _error(429, 'Too Many Requests');
      case Fault.http500:
        return _error(500, 'Backend Error');
      case Fault.html:
        return http.StreamedResponse(
            Stream.value(utf8.encode('<html><body>Please log in to the Wi-Fi</body></html>')), 200,
            headers: {'content-type': 'text/html'});
      case Fault.lostAnswer:
        throw StateError('handled before');
      case Fault.truncatedJson:
        return http.StreamedResponse(
            Stream.value(utf8.encode('{"items": [{"id": "x", "summary": "Cut o')), 200,
            headers: {'content-type': 'application/json'});
    }
  }

  Future<http.StreamedResponse> _handle(http.BaseRequest r, http.ByteStream body) async {
    final text = await body.bytesToString();
    final url = r.url;

    http.StreamedResponse log(String key, http.StreamedResponse res, [Fault? f]) {
      answers.add(Answer(key, f, res.statusCode));
      return res;
    }

    Future<http.StreamedResponse> failWith(String key, Fault f) async {
      // A stalled answer never ends, so it is logged as it starts.
      if (f == Fault.stallBeforeHeaders || f == Fault.stallMidBody) {
        answers.add(Answer(key, f, 0));
        return _faulty(f, url);
      }
      try {
        final res = await _faulty(f, url);
        return log(key, res, f);
      } catch (_) {
        answers.add(Answer(key, f, 0));
        rethrow;
      }
    }

    if (url.host == 'oauth2.googleapis.com') {
      if (url.path == '/revoke') return log('revoke', _json({}));
      final f = _faultFor(Target.token);
      if (f != null) return failWith('token', f);
      final form = Uri.splitQueryString(text);
      if (form['grant_type'] == 'refresh_token' && form['refresh_token'] != refreshToken) {
        return log('token', _json({'error': 'invalid_grant'}, 400));
      }
      final t = 'at${++_tokenSerial}';
      _validTokens.add(t);
      return log('token', _json({'access_token': t, 'expires_in': expiresIn}));
    }

    final path = url.path.replaceFirst('/calendar/v3', '');
    final method = r.method;
    final auth = r.headers['Authorization'] ?? '';

    // Which request is this?
    final m = RegExp(r'^/calendars/([^/]+)/events(?:/([^/]+))?$').firstMatch(path);
    final cal = m == null ? null : Uri.decodeComponent(m.group(1)!);
    final eventId = m?.group(2) == null ? null : Uri.decodeComponent(m!.group(2)!);
    final kind = path == '/users/me/calendarList'
        ? Target.calendarList
        : m != null && method == 'GET' && eventId == null
            ? Target.events
            : m != null && method != 'GET'
                ? Target.writes
                : Target.reads;
    final key = '$method ${m != null ? 'events/$cal${eventId == null ? '' : '/$eventId'}' : path}';

    // The network misbehaves before Google looks at the token.
    final f = _faultFor(kind,
        calendar: cal, firstPage: (url.queryParameters['pageToken'] ?? '').isEmpty);
    if (f == Fault.lostAnswer) {
      // Done on the server, answer never arrives.
      await _handle(r, http.ByteStream.fromBytes(utf8.encode(text)));
      answers.add(Answer(key, f, 0));
      throw http.ClientException('Connection reset by peer', url);
    }
    if (f != null && f != Fault.http401) return failWith(key, f);

    if (f == Fault.http401 || !_validTokens.contains(auth.replaceFirst('Bearer ', ''))) {
      return log(key, _error(401, 'Invalid Credentials'), f ?? Fault.http401);
    }

    http.StreamedResponse ok(Object o, [int status = 200]) => log(key, _json(o, status));
    http.StreamedResponse err(int status, String message) =>
        log(key, _error(status, message));

    if (path == '/users/me/settings/timezone') {
      return ok({'value': 'Europe/Zurich'});
    }
    if (path == '/users/me/calendarList' && method == 'GET') {
      final live = calendars.where((c) => !c.deleted).toList();
      final start = int.tryParse(url.queryParameters['pageToken'] ?? '') ?? 0;
      final page = live.skip(start).take(calendarPageSize).toList();
      final next = start + page.length;
      return ok({
        'items': [
          for (final c in page)
            {
              'id': c.id,
              'summary': c.summary,
              'accessRole': c.role,
              if (c.primary) 'primary': true,
              'backgroundColor': '#9fe1e7',
              'defaultReminders': [
                {'method': 'popup', 'minutes': 10},
                {'method': 'email', 'minutes': 30},
              ],
            },
        ],
        if (next < live.length) 'nextPageToken': '$next',
      });
    }
    if (m == null) return err(404, 'Not Found');
    final known = calendars.any((c) => c.id == cal && !c.deleted);
    if (!known) return err(404, 'Not Found');
    final store = _events[cal]!;

    if (method == 'GET' && eventId == null) {
      final q = url.queryParameters;
      final from = DateTime.parse(q['timeMin']!), to = DateTime.parse(q['timeMax']!);
      if (q['singleEvents'] != 'true') return err(400, 'singleEvents expected');
      final matching = <Map<String, Object?>>[];
      // A listing is answered from one state, all its pages: the lag counts
      // the first page of each, later pages follow it (as Google's page tokens
      // do), or the pages would not fit together.
      final firstPage = (q['pageToken'] ?? '').isEmpty;
      final bool lagging;
      if (firstPage) {
        lagging = _staleLeft > 0 && _stale != null;
        if (lagging) {
          _staleLeft--;
          staleServed++;
        }
        _pageLag[cal!] = lagging;
      } else {
        lagging = (_pageLag[cal!] ?? false) && _stale != null;
      }
      for (final e in _expanded(cal!, old: lagging ? _stale : null)) {
        if (e['status'] == 'cancelled' && !leakCancelled) continue;
        final s = e['start'], en = e['end'];
        // Events with no usable times are sent as they are; the app decides.
        final a = s is Map ? _parse(s, s['date'] != null) : null;
        final b = en is Map ? _parse(en, s is Map && s['date'] != null) : null;
        if (a == null || b == null || (a.isBefore(to.toLocal()) && b.isAfter(from.toLocal()))) {
          matching.add(e);
        }
      }
      matching.sort((x, y) => '${(x['start'] as Map?)?['dateTime'] ?? (x['start'] as Map?)?['date']}'
          .compareTo('${(y['start'] as Map?)?['dateTime'] ?? (y['start'] as Map?)?['date']}'));
      final size = [eventPageSize, int.tryParse(q['maxResults'] ?? '') ?? 250, 2500]
          .reduce((a, b) => a < b ? a : b);
      final start = int.tryParse(q['pageToken'] ?? '') ?? 0;
      final page = matching.skip(start).take(size).toList();
      final next = start + page.length;
      final answer = {
        'kind': 'calendar#events',
        'items': page,
        if (next < matching.length) 'nextPageToken': '$next',
      };
      if (_held > 0) {
        // The answer is what the server said when asked; it arrives later.
        _held--;
        final gate = _gate!;
        answers.add(Answer('$key (held)', null, 200));
        await gate.future;
      }
      return ok(answer);
    }
    if (method == 'POST' && eventId == null) {
      if (calendars.firstWhere((c) => c.id == cal).role == 'reader') {
        return err(403, 'Forbidden');
      }
      _beforeWrite();
      final e = jsonDecode(text) as Map<String, Object?>;
      // A client-chosen id, like Google: a second create with it is a 409.
      final sent = e['id'];
      if (sent is String && (store.containsKey(sent) || _deletedIds.contains(sent))) {
        return err(409, 'The requested identifier already exists.');
      }
      final id = sent is String ? sent : 'g${++_n}';
      store[id] = _cleaned({'id': id, 'status': 'confirmed', ...e});
      writes.add('POST ${e['summary']}');
      return ok(store[id]!);
    }
    if (eventId != null) {
      final direct = store[eventId];
      final master = direct == null ? _masterOf(cal!, eventId) : null;
      if (direct == null && master == null) {
        return _deletedIds.contains(eventId)
            ? err(410, 'Resource has been deleted')
            : err(404, 'Not Found');
      }
      if (method == 'GET') {
        if (direct != null) return ok(direct);
        final inst = _expanded(cal!).firstWhere((e) => e['id'] == eventId);
        return ok(inst);
      }
      if (method == 'PATCH') {
        if (direct != null && direct['status'] == 'cancelled') {
          return err(404, 'Not Found');
        }
        _beforeWrite();
        final patch = jsonDecode(text) as Map<String, Object?>;
        if (direct != null) {
          _merge(direct, patch);
        } else {
          final o = _overrides.putIfAbsent(cal!, () => {}).putIfAbsent(eventId, () => {});
          _merge(o, patch);
        }
        writes.add('PATCH $eventId');
        return ok(direct ?? _expanded(cal!).firstWhere((e) => e['id'] == eventId));
      }
      if (method == 'DELETE') {
        _beforeWrite();
        _deleteOn(cal!, eventId);
        writes.add('DELETE $eventId');
        return log(key, http.StreamedResponse(const Stream.empty(), 204));
      }
    }
    return err(404, 'Not Found');
  }

  void _deleteOn(String cal, String id) {
    if (_events[cal]!.remove(id) != null) {
      _deletedIds.add(id);
      return;
    }
    // One occurrence of a series: cancelled on its own.
    _overrides.putIfAbsent(cal, () => {}).putIfAbsent(id, () => {})['status'] = 'cancelled';
  }

  /// Fields Google stores: null ones are not kept.
  static Map<String, Object?> _cleaned(Map<String, Object?> m) {
    final out = <String, Object?>{};
    m.forEach((k, v) {
      if (v == null) return;
      out[k] = v is Map<String, Object?> ? _cleaned(v) : v;
    });
    return out;
  }

  /// PATCH semantics: given fields replace, null removes, objects merge.
  static void _merge(Map<String, Object?> into, Map<String, Object?> patch) {
    patch.forEach((k, v) {
      if (v == null) {
        into.remove(k);
      } else if (v is Map<String, Object?> && into[k] is Map<String, Object?>) {
        _merge(into[k] as Map<String, Object?>, v);
      } else {
        into[k] = v is Map<String, Object?> ? _cleaned(v) : v;
      }
    });
  }
}
