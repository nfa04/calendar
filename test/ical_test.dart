import 'package:calendar_masha/calendar/ical.dart';
import 'package:flutter_test/flutter_test.dart';

String _ics(String lines) => 'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:x\r\n$lines\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';

void main() {
  DateTime start(String lines) =>
      parseEvents(_ics(lines), id: 'i', calendarId: 'c').single.start;

  group('B2: TZID', () {
    test('a time in New York is that instant, whatever zone the Mac is in', () {
      final t = start('DTSTART;TZID=America/New_York:20261202T090000\r\nDTEND;TZID=America/New_York:20261202T100000');
      // 09:00 in New York in December is 14:00 UTC (15:00 in Zurich).
      expect(t.toUtc(), DateTime.utc(2026, 12, 2, 14));
    });

    test('summer time of the other zone is respected', () {
      final t = start('DTSTART;TZID=America/New_York:20260702T090000\r\nDTEND;TZID=America/New_York:20260702T100000');
      expect(t.toUtc(), DateTime.utc(2026, 7, 2, 13));
    });

    test('Windows zone names and a path-style TZID work', () {
      expect(
          start('DTSTART;TZID=Eastern Standard Time:20261202T090000\r\nDTEND;TZID=Eastern Standard Time:20261202T100000').toUtc(),
          DateTime.utc(2026, 12, 2, 14));
      expect(
          start('DTSTART;TZID=/mozilla.org/20050126_1/America/New_York:20261202T090000\r\nDTEND:20261202T100000Z').toUtc(),
          DateTime.utc(2026, 12, 2, 14));
    });

    test('an unknown zone is read as local time, without a crash', () {
      final t = start('DTSTART;TZID=Nowhere/Land:20261202T090000\r\nDTEND;TZID=Nowhere/Land:20261202T100000');
      expect(t, DateTime(2026, 12, 2, 9));
      final w = start('DTSTART;TZID="(UTC+01:00) Somewhere":20261202T090000\r\nDTEND:20261202T100000Z');
      expect(w, DateTime(2026, 12, 2, 9));
    });

    test('no zone and a Z time are as before', () {
      expect(start('DTSTART:20261202T090000\r\nDTEND:20261202T100000'), DateTime(2026, 12, 2, 9));
      expect(start('DTSTART:20261202T090000Z\r\nDTEND:20261202T100000Z'),
          DateTime.utc(2026, 12, 2, 9).toLocal());
    });
  });

  group('B3: all-day DURATION', () {
    test('P1D ends on the next calendar date (also on the clock-change day)', () {
      final e = parseEvents(_ics('DTSTART;VALUE=DATE:20260329\r\nDURATION:P1D'),
              id: 'i', calendarId: 'c')
          .single;
      expect(e.isAllDay, isTrue);
      expect(e.end, DateTime(2026, 3, 30));
    });

    test('P2W and P3D add days by date', () {
      DateTime end(String d) => parseEvents(_ics('DTSTART;VALUE=DATE:20261025\r\nDURATION:$d'),
              id: 'i', calendarId: 'c')
          .single
          .end;
      expect(end('P3D'), DateTime(2026, 10, 28));
      expect(end('P2W'), DateTime(2026, 11, 8));
    });
  });
}
