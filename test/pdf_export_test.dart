import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/export/export_style.dart';
import 'package:calendar_masha/export/pdf_export.dart';
import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/photos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as im;
import 'package:pen_ink/pen_ink.dart';

/// A PDF with a bit of everything, for the tests and for looking at.
NotebookPdf sample({List<NotePage> pages = const [], ExportStyle style = ExportStyle.classic}) {
  final img = im.Image(width: 600, height: 400);
  for (final px in img) {
    px..r = 60 + px.x * 0.3..g = 120 + px.y * 0.3..b = 200 - px.x * 0.2;
  }
  final jpeg = Uint8List.fromList(im.encodeJpg(img));
  final wave = InkStroke(
    points: [for (var i = 0; i < 80; i++) Offset(30 + i * 4.0, 90 + 25 * math.sin(i / 6))],
    pressures: [for (var i = 0; i < 80; i++) 0.3 + 0.6 * (i / 80)],
    width: 2.4,
    tool: InkTool.fountain,
    color: 2,
  );
  final hi = InkStroke(
      points: [const Offset(20, 60), const Offset(300, 62)],
      width: 12,
      tool: InkTool.highlighter,
      color: 3);
  return NotebookPdf(
    font: File(style.look.fontAsset).readAsBytesSync(),
    thinFont: File(style.look.thinFontAsset).readAsBytesSync(),
    page: const Size(520, 780),
    style: style,
    source: ExportSource(
      calendar: (id) => const CalendarInfo(id: 'c', name: 'Work', colorHex: '#3366CC'),
      events: (d) => d.day % 2 == 0
          ? [
              CalendarEvent(
                  id: '1', calendarId: 'c', title: 'Team sync', location: 'Room 4', attendees: const [Attendee(email: 'a@x.org', name: 'Anna'), Attendee(email: 'b@x.org')], start: DateTime(d.year, d.month, d.day, 9), end: DateTime(d.year, d.month, d.day, 10)),
              CalendarEvent(
                  id: '2', calendarId: 'c', title: 'Dentist', start: DateTime(d.year, d.month, d.day), end: DateTime(d.year, d.month, d.day), isAllDay: true),
            ]
          : const [],
      note: (k) => k.startsWith('2026-11-2') || k.startsWith('page-')
          ? 'Купить молоко и хлеб. A longer note that has to wrap onto a second line because it is long.\nSecond paragraph.'
          : '',
      dayColor: (d) => d.day == 24 ? 0xFFC6E2F7 : null,
      ink: (k) => k == '2026-11-23' || k == 'page-a' ? [hi, wave] : const [],
      photos: (k) => k == '2026-11-24' || k == 'page-a'
          ? [
              (
                PhotoPlacement(id: 'ab12cd', section: k, x: 0.78, y: 0.55, width: 0.3, rotation: 0.06, aspect: 1.5),
                jpeg
              ),
              (
                PhotoPlacement(id: 'zz99', section: k, x: 0.45, y: 0.6, width: 0.25, rotation: -0.05, aspect: 1.5),
                jpeg
              ),
            ]
          : const [],
      pages: pages,
    ),
  );
}

void main() {
  test('builds a PDF of weeks, months, years and notes pages', () async {
    final pdf = sample(pages: [
      const NotePage(id: 'a', paper: Paper.lined, created: 1),
      const NotePage(id: 'b', paper: Paper.dotted, created: 2),
      const NotePage(id: 'c', paper: Paper.grid, created: 3),
    ])
      ..addWeek(DateTime(2026, 11, 23))
      ..addMonth(2026, 11)
      ..addYear(2026)
      ..addNotes();
    expect(pdf.spreads, 5);
    final bytes = await pdf.save();
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final out = Platform.environment['PDF_OUT'];
    if (out != null) File(out).writeAsBytesSync(bytes);
  });

  for (final style in ExportStyle.values) {
    test('builds a PDF in the ${style.name} style', () async {
      final pdf = sample(style: style, pages: [
        const NotePage(id: 'a', paper: Paper.dotted, created: 1),
      ])
        ..addWeek(DateTime(2026, 11, 23))
        ..addMonth(2026, 11)
        ..addYear(2026)
        ..addNotes();
      expect(pdf.spreads, 4);
      final bytes = await pdf.save();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      final dir = Platform.environment['PDF_OUT_DIR'];
      if (dir != null) File('$dir/${style.name}.pdf').writeAsBytesSync(bytes);
    });
  }
}
