import 'dart:convert';

import 'models.dart';

/// Minimal iCalendar (RFC 5545) reading and editing for the CalDAV backend.
///
/// Times: `...Z` is UTC and converted to local, a date is an all-day value,
/// and anything else (including `TZID=` times) is read as local time. New and
/// changed times are always written as UTC or dates.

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
  return (DateTime(g(1), g(2), g(3), g(4), g(5), g(6)), false);
}

Duration? parseDuration(String v) {
  final m = RegExp(r'^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
      .firstMatch(v.trim());
  if (m == null) return null;
  int g(int i) => int.parse(m.group(i) ?? '0');
  final d = Duration(
      days: g(2) * 7 + g(3), hours: g(4), minutes: g(5), seconds: g(6));
  return m.group(1) == '-' ? -d : d;
}

/// The VEVENTs of an iCalendar document, as lists of properties.
List<List<IcalProp>> _vevents(String ics) {
  final events = <List<IcalProp>>[];
  List<IcalProp>? cur;
  for (final line in unfoldLines(ics)) {
    final up = line.toUpperCase();
    if (up == 'BEGIN:VEVENT') {
      cur = [];
    } else if (up == 'END:VEVENT') {
      if (cur != null) events.add(cur);
      cur = null;
    } else if (cur != null) {
      final p = parseLine(line);
      if (p != null) cur.add(p);
    }
  }
  return events;
}

/// Events found in [ics]. [id] and [calendarId] are copied to every event.
List<CalendarEvent> parseEvents(String ics,
    {required String id, required String calendarId}) {
  final result = <CalendarEvent>[];
  for (final props in _vevents(ics)) {
    IcalProp? find(String n) {
      for (final p in props) {
        if (p.name == n) return p;
      }
      return null;
    }

    if (find('STATUS')?.value.toUpperCase() == 'CANCELLED') continue;
    final ds = find('DTSTART');
    final startP = ds == null ? null : parseTime(ds);
    if (startP == null) continue;
    final (start, allDay) = startP;
    DateTime end;
    final de = find('DTEND');
    final dur = find('DURATION');
    if (de != null && parseTime(de) != null) {
      end = parseTime(de)!.$1;
    } else if (dur != null && parseDuration(dur.value) != null) {
      end = start.add(parseDuration(dur.value)!);
    } else {
      end = allDay ? DateTime(start.year, start.month, start.day + 1) : start;
    }
    result.add(CalendarEvent(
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
    ));
  }
  return result;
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
      'END:VEVENT',
      'END:VCALENDAR',
    ]);

/// True if the document's main event repeats.
bool isRecurring(String ics) => unfoldLines(ics)
    .any((l) => l.toUpperCase().startsWith('RRULE'));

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
}) {
  final lines = unfoldLines(ics);
  final changesTime = start != null || end != null || isAllDay != null;
  if (changesTime && isRecurring(ics)) {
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
  final drop = <String>{
    'DTSTAMP',
    'LAST-MODIFIED',
    if (title != null) 'SUMMARY',
    if (description != null) 'DESCRIPTION',
    if (location != null) 'LOCATION',
    if (attendees != null) 'ATTENDEE',
    if (changesTime) ...['DTSTART', 'DTEND', 'DURATION'],
  };
  final kept = [for (final l in body) if (!drop.contains(nameOf(l))) l];

  final added = <String>[
    'DTSTAMP:${formatUtc(DateTime.now())}',
    'LAST-MODIFIED:${formatUtc(DateTime.now())}',
    if (title != null) 'SUMMARY:${escapeText(title)}',
    if (description != null && description.isNotEmpty)
      'DESCRIPTION:${escapeText(description)}',
    if (location != null && location.isNotEmpty)
      'LOCATION:${escapeText(location)}',
    if (attendees != null) for (final a in attendees) _attendeeLine(a),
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
    ...lines.sublist(e),
  ]);
}
