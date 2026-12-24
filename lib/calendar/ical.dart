import 'dart:convert';

import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'models.dart';

/// Minimal iCalendar (RFC 5545) reading and editing for the CalDAV backend.
///
/// Times: `...Z` is UTC and converted to local, a date is an all-day value,
/// a `TZID=` time is read in that zone (IANA names, and the usual Windows
/// names) and converted to local, and a time with no zone, or a zone this
/// does not know, is read as local time. New and changed times are always
/// written as UTC or dates.

class IcalProp {
  IcalProp(this.name, this.params, this.value);
  final String name;
  final Map<String, String> params;
  final String value;
}

/// Splits [text] into logical lines, undoing RFC 5545 line folding.
List<String> unfoldLines(String text) {
  final out = <String>[];
  for (final raw in text.split(RegExp(r'\r?\n'))) {
    if (raw.isEmpty) continue;
    if ((raw.startsWith(' ') || raw.startsWith('\t')) && out.isNotEmpty) {
      out[out.length - 1] += raw.substring(1);
    } else {
      out.add(raw);
    }
  }
  return out;
}

IcalProp? parseLine(String line) {
  // The first ':' outside double quotes ends the name and parameters.
  var inQuotes = false;
  var colon = -1;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == '"') inQuotes = !inQuotes;
    if (c == ':' && !inQuotes) {
      colon = i;
      break;
    }
  }
  if (colon < 0) return null;
  final head = line.substring(0, colon);
  final value = line.substring(colon + 1);
  final parts = <String>[];
  var start = 0;
  inQuotes = false;
  for (var i = 0; i < head.length; i++) {
    if (head[i] == '"') inQuotes = !inQuotes;
    if (head[i] == ';' && !inQuotes) {
      parts.add(head.substring(start, i));
      start = i + 1;
    }
  }
  parts.add(head.substring(start));
  final params = <String, String>{};
  for (final p in parts.skip(1)) {
    final eq = p.indexOf('=');
    if (eq > 0) {
      params[p.substring(0, eq).toUpperCase()] =
          p.substring(eq + 1).replaceAll('"', '');
    }
  }
  return IcalProp(parts.first.toUpperCase(), params, value);
}

String unescapeText(String v) {
  final b = StringBuffer();
  for (var i = 0; i < v.length; i++) {
    final c = v[i];
    if (c == r'\' && i + 1 < v.length) {
      final n = v[++i];
      b.write(n == 'n' || n == 'N' ? '\n' : n);
    } else {
      b.write(c);
    }
  }
  return b.toString();
}

String escapeText(String v) => v
    .replaceAll(r'\', r'\\')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,')
    .replaceAll(RegExp(r'\r?\n'), r'\n');

String _two(int n) => n.toString().padLeft(2, '0');

String formatUtc(DateTime t) {
  final u = t.toUtc();
  return '${u.year.toString().padLeft(4, '0')}${_two(u.month)}${_two(u.day)}'
      'T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
}

String formatDate(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}${_two(t.month)}${_two(t.day)}';

/// Parses a DTSTART/DTEND value; returns the time and whether it is a date.
(DateTime, bool)? parseTime(IcalProp p) {
  final v = p.value.trim();
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$')
      .firstMatch(v);
  if (m == null) return null;
  int g(int i) => int.parse(m.group(i) ?? '0');
  final dateOnly = m.group(4) == null || p.params['VALUE'] == 'DATE';
  if (dateOnly) return (DateTime(g(1), g(2), g(3)), true);
  if (m.group(7) == 'Z') {
    return (DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6)).toLocal(), false);
  }
  final zone = _zone(p.params['TZID']);
  if (zone != null) {
    final t = tz.TZDateTime(zone, g(1), g(2), g(3), g(4), g(5), g(6));
    return (DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch), false);
  }
  return (DateTime(g(1), g(2), g(3), g(4), g(5), g(6)), false);
}

bool _tzReady = false;

/// The zone called [name] in a TZID, or null when it is not known.
tz.Location? _zone(String? name) {
  if (name == null || name.trim().isEmpty) return null;
  try {
    if (!_tzReady) {
      tzdata.initializeTimeZones();
      _tzReady = true;
    }
    var n = name.trim();
    // "/mozilla.org/20050126_1/America/New_York" and the like.
    final m = RegExp(r'(?:^|/)([A-Za-z_]+(?:/[A-Za-z0-9_+\-]+){1,2})$').firstMatch(n);
    if (m != null) n = m.group(1)!;
    n = _windowsZones[n] ?? n;
    return tz.getLocation(n);
  } catch (_) {
    return null; // unknown: read as local time
  }
}

/// Zone names Outlook and Exchange write, to the IANA names.
const _windowsZones = {
  'UTC': 'UTC',
  'GMT Standard Time': 'Europe/London',
  'W. Europe Standard Time': 'Europe/Berlin',
  'Central Europe Standard Time': 'Europe/Budapest',
  'Romance Standard Time': 'Europe/Paris',
  'Central European Standard Time': 'Europe/Warsaw',
  'E. Europe Standard Time': 'Europe/Chisinau',
  'GTB Standard Time': 'Europe/Bucharest',
  'FLE Standard Time': 'Europe/Kiev',
  'Russian Standard Time': 'Europe/Moscow',
  'Turkey Standard Time': 'Europe/Istanbul',
  'Eastern Standard Time': 'America/New_York',
  'Central Standard Time': 'America/Chicago',
  'Mountain Standard Time': 'America/Denver',
  'US Mountain Standard Time': 'America/Phoenix',
  'Pacific Standard Time': 'America/Los_Angeles',
  'Alaskan Standard Time': 'America/Anchorage',
  'Hawaiian Standard Time': 'Pacific/Honolulu',
  'Atlantic Standard Time': 'America/Halifax',
  'E. South America Standard Time': 'America/Sao_Paulo',
  'India Standard Time': 'Asia/Kolkata',
  'China Standard Time': 'Asia/Shanghai',
  'Tokyo Standard Time': 'Asia/Tokyo',
  'Korea Standard Time': 'Asia/Seoul',
  'Singapore Standard Time': 'Asia/Singapore',
  'AUS Eastern Standard Time': 'Australia/Sydney',
  'New Zealand Standard Time': 'Pacific/Auckland',
  'South Africa Standard Time': 'Africa/Johannesburg',
  'Arab Standard Time': 'Asia/Riyadh',
  'Israel Standard Time': 'Asia/Jerusalem',
};

Duration? parseDuration(String v) {
  final m = RegExp(r'^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
      .firstMatch(v.trim());
  if (m == null) return null;
  int g(int i) => int.parse(m.group(i) ?? '0');
  final d = Duration(
      days: g(2) * 7 + g(3), hours: g(4), minutes: g(5), seconds: g(6));
  return m.group(1) == '-' ? -d : d;
}

/// The VEVENTs of an iCalendar document: each one's own properties, and
/// those of each of its alarms (other nested parts are skipped).
List<({List<IcalProp> props, List<List<IcalProp>> alarms})> _vevents(String ics) {
  final events = <({List<IcalProp> props, List<List<IcalProp>> alarms})>[];
  List<IcalProp>? cur;
  var alarms = <List<IcalProp>>[];
  List<IcalProp>? alarm;
  var depth = 0; // nesting inside the VEVENT
  for (final line in unfoldLines(ics)) {
    final up = line.toUpperCase();
    if (cur == null) {
      if (up == 'BEGIN:VEVENT') {
        cur = [];
        alarms = [];
        depth = 0;
      }
      continue;
    }
    if (up.startsWith('BEGIN:')) {
      depth++;
      if (depth == 1 && up == 'BEGIN:VALARM') alarm = [];
    } else if (up.startsWith('END:')) {
      if (depth == 0) {
        events.add((props: cur, alarms: alarms));
        cur = null;
      } else {
        if (depth == 1 && alarm != null) {
          alarms.add(alarm);
          alarm = null;
        }
        depth--;
      }
    } else {
      final p = parseLine(line);
      if (p == null) continue;
      if (depth == 0) {
        cur.add(p);
      } else if (depth == 1) {
        alarm?.add(p);
      }
    }
  }
  return events;
}

/// How long before the start an alarm goes off; null for alarms at a fixed
/// time or relative to the end.
Duration? _alarmBefore(List<IcalProp> alarm) {
  for (final p in alarm) {
    if (p.name != 'TRIGGER') continue;
    if (p.params['VALUE'] == 'DATE-TIME' || p.params['RELATED'] == 'END') return null;
    final d = parseDuration(p.value);
    return d == null ? null : -d;
  }
  return null;
}

/// Events found in [ics]. [id] and [calendarId] are copied to every event.
List<CalendarEvent> parseEvents(String ics,
        {required String id, required String calendarId}) =>
    [
      for (final v in _vevents(ics))
        ?_event(v.props, v.alarms, id: id, calendarId: calendarId),
    ];

/// One VEVENT as an event; null for a cancelled or undated one.
CalendarEvent? _event(List<IcalProp> props, List<List<IcalProp>> alarms,
    {required String id, required String calendarId}) {
  {
    IcalProp? find(String n) {
      for (final p in props) {
        if (p.name == n) return p;
      }
      return null;
    }

    if (find('STATUS')?.value.toUpperCase() == 'CANCELLED') return null;
    final ds = find('DTSTART');
    final startP = ds == null ? null : parseTime(ds);
    if (startP == null) return null;
    final (start, allDay) = startP;
    DateTime end;
    final de = find('DTEND');
    final dur = find('DURATION');
    if (de != null && parseTime(de) != null) {
      end = parseTime(de)!.$1;
    } else if (dur != null && parseDuration(dur.value) != null) {
      final d = parseDuration(dur.value)!;
      // A date plus days is the date that many days on (a day is not
      // always 24 hours on the wall clock).
      end = allDay
          ? DateTime(start.year, start.month, start.day + d.inDays,
              d.inHours % 24, d.inMinutes % 60, d.inSeconds % 60)
          : start.add(d);
    } else {
      end = allDay ? DateTime(start.year, start.month, start.day + 1) : start;
    }
    return CalendarEvent(
      id: id,
      calendarId: calendarId,
      title: unescapeText(find('SUMMARY')?.value ?? ''),
      start: start,
      end: end,
      isAllDay: allDay,
      description: find('DESCRIPTION') == null
          ? null
          : unescapeText(find('DESCRIPTION')!.value),
      location: find('LOCATION') == null
          ? null
          : unescapeText(find('LOCATION')!.value),
      attendees: [
        for (final p in props)
          if (p.name == 'ATTENDEE')
            Attendee(
              email: p.value.replaceFirst(RegExp('^mailto:', caseSensitive: false), ''),
              name: p.params['CN'],
            ),
      ],
      extras: EventExtras(
        reminders: [
          for (final a in alarms) ?_alarmBefore(a),
        ]..sort(),
        repeat: find('RRULE')?.value,
        busy: find('TRANSP')?.value.toUpperCase() != 'TRANSPARENT',
        url: find('URL')?.value,
      ),
      recurring: find('RRULE') != null || find('RECURRENCE-ID') != null,
      // Occurrences share one file: moving or deleting one would change all.
      canChangeOccurrence:
          find('RRULE') == null && find('RECURRENCE-ID') == null,
    );
  }
}

String _fold(String line) {
  if (utf8.encode(line).length <= 75) return line;
  final out = StringBuffer();
  var bytes = 0;
  var first = true;
  for (final r in line.runes) {
    final ch = String.fromCharCode(r);
    final n = utf8.encode(ch).length;
    if (bytes + n > (first ? 75 : 74)) {
      out.write('\r\n ');
      bytes = 0;
      first = false;
    }
    out.write(ch);
    bytes += n;
  }
  return out.toString();
}

List<String> _timeLines(DateTime start, DateTime end, bool allDay) => allDay
    ? ['DTSTART;VALUE=DATE:${formatDate(start)}', 'DTEND;VALUE=DATE:${formatDate(end)}']
    : ['DTSTART:${formatUtc(start)}', 'DTEND:${formatUtc(end)}'];

String _attendeeLine(Attendee a) =>
    'ATTENDEE;${a.name == null ? '' : 'CN="${a.name!.replaceAll('"', '')}";'}'
    'ROLE=REQ-PARTICIPANT:mailto:${a.email}';

String _join(List<String> lines) => '${lines.map(_fold).join('\r\n')}\r\n';

String _trigger(Duration before) {
  final m = before.inMinutes;
  if (m == 0) return 'PT0S';
  if (m % (24 * 60) == 0) return '-P${m ~/ (24 * 60)}D';
  if (m % 60 == 0) return '-PT${m ~/ 60}H';
  return '-PT${m}M';
}

List<String> _alarmLines(Duration before) => [
      'BEGIN:VALARM',
      'ACTION:DISPLAY',
      'DESCRIPTION:Reminder',
      'TRIGGER:${_trigger(before)}',
      'END:VALARM',
    ];

/// Properties for [x]'s repeat, busy/free and link (not its reminders,
/// which are components).
List<String> _extraLines(EventExtras x) => [
      if (x.repeat != null && x.repeat!.isNotEmpty) 'RRULE:${x.repeat}',
      if (x.busy != null) 'TRANSP:${x.busy! ? 'OPAQUE' : 'TRANSPARENT'}',
      if (x.url != null && x.url!.isNotEmpty) 'URL:${x.url}',
    ];

/// A new single-event calendar document.
String buildEvent({
  required String uid,
  required String title,
  required DateTime start,
  required DateTime end,
  required bool isAllDay,
  String? description,
  String? location,
  List<Attendee> attendees = const [],
  EventExtras extras = const EventExtras(),
}) =>
    _join([
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//org.nfa04.calendar//EN',
      'BEGIN:VEVENT',
      'UID:$uid',
      'DTSTAMP:${formatUtc(DateTime.now())}',
      ..._timeLines(start, end, isAllDay),
      'SUMMARY:${escapeText(title)}',
      if (description != null && description.isNotEmpty)
        'DESCRIPTION:${escapeText(description)}',
      if (location != null && location.isNotEmpty)
        'LOCATION:${escapeText(location)}',
      for (final a in attendees) _attendeeLine(a),
      ..._extraLines(extras),
      for (final r in extras.reminders ?? const <Duration>[]) ..._alarmLines(r),
      'END:VEVENT',
      'END:VCALENDAR',
    ]);

/// The document's main event: the series itself rather than a changed
/// occurrence (which has a RECURRENCE-ID).
CalendarEvent? mainEvent(String ics, {required String id, required String calendarId}) {
  for (final v in _vevents(ics)) {
    if (v.props.any((p) => p.name == 'RECURRENCE-ID')) continue;
    return _event(v.props, v.alarms, id: id, calendarId: calendarId);
  }
  return null;
}

/// True if an event of the document repeats. Only the events' own properties
/// count: the time zones beside them have an RRULE too (summer time).
bool isRecurring(String ics) =>
    _vevents(ics).any((v) => v.props.any((p) => p.name == 'RRULE'));

/// Applies changes to the main VEVENT of [ics], keeping everything else
/// (alarms, categories, unknown properties) as it was. Null = unchanged;
/// an empty description/location removes the property. Throws
/// [CalendarException] for time changes on a repeating event.
String applyEdits(
  String ics, {
  String? title,
  DateTime? start,
  DateTime? end,
  bool? isAllDay,
  String? description,
  String? location,
  List<Attendee>? attendees,
  EventExtras? extras,
}) {
  final lines = unfoldLines(ics);
  final changesTime = start != null || end != null || isAllDay != null;
  // (Ending the repeat at the same time is fine.)
  if (changesTime && isRecurring(ics) && extras?.repeat != '') {
    throw const CalendarException(
        "Changing the time of a repeating event isn't supported here.");
  }
  // Main event: first VEVENT without RECURRENCE-ID.
  var s = -1, e = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].toUpperCase() == 'BEGIN:VEVENT') {
      var j = i + 1;
      var override = false;
      while (j < lines.length && lines[j].toUpperCase() != 'END:VEVENT') {
        if (lines[j].toUpperCase().startsWith('RECURRENCE-ID')) override = true;
        j++;
      }
      if (!override) {
        s = i;
        e = j;
        break;
      }
      i = j;
    }
  }
  if (s < 0) throw const CalendarException('The event could not be read.');

  final body = lines.sublist(s + 1, e);
  String nameOf(String l) => (parseLine(l)?.name) ?? '';
  final x = extras ?? const EventExtras();
  final drop = <String>{
    if (x.repeat != null) 'RRULE',
    if (x.busy != null) 'TRANSP',
    if (x.url != null) 'URL',
    'DTSTAMP',
    'LAST-MODIFIED',
    if (title != null) 'SUMMARY',
    if (description != null) 'DESCRIPTION',
    if (location != null) 'LOCATION',
    if (attendees != null) 'ATTENDEE',
    if (changesTime) ...['DTSTART', 'DTEND', 'DURATION'],
  };
  // Only the event's own properties are dropped, never those of its
  // alarms; with new reminders, the old alarms go.
  final kept = <String>[];
  var depth = 0;
  var skipping = false;
  for (final l in body) {
    final up = l.toUpperCase();
    if (up.startsWith('BEGIN:')) {
      depth++;
      if (depth == 1) skipping = x.reminders != null && up == 'BEGIN:VALARM';
      if (!skipping) kept.add(l);
    } else if (up.startsWith('END:')) {
      if (!skipping) kept.add(l);
      depth--;
      if (depth == 0) skipping = false;
    } else if (depth > 0) {
      if (!skipping) kept.add(l);
    } else if (!drop.contains(nameOf(l))) {
      kept.add(l);
    }
  }

  final added = <String>[
    'DTSTAMP:${formatUtc(DateTime.now())}',
    'LAST-MODIFIED:${formatUtc(DateTime.now())}',
    if (title != null) 'SUMMARY:${escapeText(title)}',
    if (description != null && description.isNotEmpty)
      'DESCRIPTION:${escapeText(description)}',
    if (location != null && location.isNotEmpty)
      'LOCATION:${escapeText(location)}',
    if (attendees != null) for (final a in attendees) _attendeeLine(a),
    ..._extraLines(x),
  ];
  if (changesTime) {
    // Missing parts come from the existing event.
    final old = parseEvents(ics, id: '', calendarId: '').firstOrNull;
    final ns = start ?? old?.start;
    final ne = end ?? old?.end;
    final ad = isAllDay ?? old?.isAllDay ?? false;
    if (ns == null || ne == null) {
      throw const CalendarException('The event could not be read.');
    }
    added.addAll(_timeLines(ns, ne, ad));
  }
  // Properties must come before nested components such as VALARM.
  var at = kept.indexWhere((l) => l.toUpperCase().startsWith('BEGIN:'));
  if (at < 0) at = kept.length;
  return _join([
    ...lines.sublist(0, s + 1),
    ...kept.sublist(0, at),
    ...added,
    ...kept.sublist(at),
    for (final r in x.reminders ?? const <Duration>[]) ..._alarmLines(r),
    ...lines.sublist(e),
  ]);
}
