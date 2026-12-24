import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Rect, Size;

import 'package:pdf/pdf.dart';
import 'package:pen_ink/pen_ink.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix4;

import '../calendar/models.dart';
import '../ink_book.dart' show InkPalette;
import '../l10n.dart';
import '../effects_settings.dart' show ThemeStyle;
import '../notes_book.dart';
import '../page_themes.dart' show themeStripHeight, themeStripInset;
import '../photos.dart';
import 'export_style.dart';
import '../page_decor.dart';

/// Everything a printout needs, looked up by the exporter as it goes.
class ExportSource {
  const ExportSource({
    required this.events,
    required this.note,
    required this.dayColor,
    required this.ink,
    required this.photos,
    this.pages = const [],
    this.weekArt,
    this.monthArt,
    this.calendar,
  });

  /// The calendar an event belongs to, when there is more than one to tell
  /// apart (otherwise null, and nothing is printed).
  final CalendarInfo? Function(String calendarId)? calendar;

  /// The picture of the week starting on a Monday, if it has one (or its
  /// month's).
  final ExportArt? Function(DateTime monday)? weekArt;

  /// The picture of a month.
  final ExportArt? Function(int year, int month)? monthArt;

  /// Calendar events of a day, in display order.
  final List<CalendarEvent> Function(DateTime day) events;

  /// A note by its storage key (`2026-11-21`, `notes-…`, `month-…`, `page-…`).
  final String Function(String key) note;

  /// A day's ARGB colour, if it has one.
  final int? Function(DateTime day) dayColor;

  /// Handwriting by section key.
  final List<InkStroke> Function(String key) ink;

  /// Photos on a section, with their JPEG bytes.
  final List<(PhotoPlacement, Uint8List)> Function(String key) photos;

  /// The notes pages, in order.
  final List<NotePage> pages;
}

/// A week's or month's picture, with its JPEG bytes.
class ExportArt {
  const ExportArt(this.jpeg, this.aspect, this.style);
  final Uint8List jpeg;
  final double aspect;
  final ThemeStyle style;
}

/// `2026-11-21`, the key days are stored under.
String dayKey(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';


// A printout does not follow the app's theme: its colours come from the
// chosen [ExportStyle]. The line height is fixed so handwriting lines up.
const _lineHeight = 28.0;

/// Builds a PDF of the notebook: real text and vector handwriting, not a
/// picture of the screen. Pages are laid out like the app's two-page spreads
/// at [page] logical pixels per page, so handwriting (stored in screen pixels)
/// lands where it was drawn, then scaled onto A4 landscape.
class NotebookPdf {
  NotebookPdf({
    required Uint8List font,
    required Uint8List thinFont,
    required this.page,
    required this.source,
    this.style = ExportStyle.classic,
  }) {
    _font = PdfTtfFont(_doc, ByteData.view(font.buffer, font.offsetInBytes, font.length));
    _thin = PdfTtfFont(
        _doc, ByteData.view(thinFont.buffer, thinFont.offsetInBytes, thinFont.length));
  }

  /// The size of one page of the book, in logical pixels.
  final Size page;
  final ExportSource source;
  final ExportStyle style;

  ExportLook get _look => style.look;
  Color get _ink => _look.ink;
  Color get _muted => _look.muted;
  Color get _rule => _look.rule;

  final _doc = PdfDocument();
  late final PdfFont _font, _thin;
  final _images = <String, PdfImage?>{};

  static const _a4 = PdfPageFormat.a4;
  double get _w => page.width * 2 + 1;

  /// How many spreads were added.
  int spreads = 0;

  Future<Uint8List> save() => _doc.save();

  // --- Spreads ---------------------------------------------------------------

  _Cv _begin(String footer) {
    spreads++;
    final fmt = _a4.landscape;
    final p = PdfPage(_doc, pageFormat: fmt);
    final g = p.getGraphics();
    const margin = 26.0, foot = 18.0;
    final k = math.min((fmt.width - 2 * margin) / _w,
        (fmt.height - 2 * margin - foot) / page.height);
    final cv = _Cv(this, g, k, (fmt.width - _w * k) / 2, margin, fmt.height);
    final paper = _look.paper;
    if (paper != null) {
      g.setFillColor(_pdf(paper));
      g.drawRect(0, 0, fmt.width, fmt.height);
      g.fillPath();
    }
    // The book: border and spine.
    if (_look.border) {
      cv.rect(Rect.fromLTWH(0, 0, _w, page.height),
          stroke: _rule, radius: 6, strokeWidth: 1);
    }
    if (_look.corners) {
      for (final d in christmasCorners(Size(_w, page.height))) {
        cv.polygon(d.points, d.color, d.alpha);
      }
    }
    if (_look.spine) {
      cv.line(Offset(page.width + 0.5, 0), Offset(page.width + 0.5, page.height), _rule, 1);
    }
    // A line of small print under it.
    final tw = cv.measure(footer, 9);
    g.setFillColor(_pdf(_muted));
    g.drawString(_font, 9, footer, (fmt.width - tw) / 2, 16);
    return cv;
  }

  /// A week: Monday to Thursday on the left, Friday to Sunday and extra
  /// notes on the right.
  void addWeek(DateTime monday) {
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    final start = monthDay(monday);
    final end = sunday.month == monday.month
        ? '${sunday.day}${L10n.isGerman ? '.' : ''}'
        : monthDay(sunday);
    final cv = _begin('$start – $end, ${sunday.year}');
    if (_look.bigNumber) {
      final n = '${_isoWeek(monday)}';
      const size = 260.0;
      cv.text(n, _w - 24 - cv.measure(n, size, thin: true), page.height - 30,
          size: size, color: _look.accent ?? _muted, thin: true, opacity: 0.08);
    }
    final top = _art(cv, source.weekArt?.call(monday));
    final h = (page.height - top - 18) / 4;
    for (var i = 0; i < 8; i++) {
      final left = i < 4;
      final box = Rect.fromLTWH(left ? 0 : page.width + 1, top + 9 + (i % 4) * h, page.width, h);
      if (i < 7) {
        final date = DateTime(monday.year, monday.month, monday.day + i);
        _daySection(cv, box,
            key: dayKey(date),
            title: dayNames[i],
            label: '${date.day}',
            date: date,
            weekend: i >= 5);
      } else {
        _daySection(cv, box,
            key: 'notes-${dayKey(monday)}', title: tr('EXTRA NOTES'));
      }
    }
  }

  /// A month as a list of days, two pages of up to 16 rows, with its notes.
  void addMonth(int year, int month) {
    final cv = _begin('${monthNames[month - 1]} $year');
    final top = _art(cv, source.monthArt?.call(year, month));
    final days = DateTime(year, month + 1, 0).day;
    const perPage = 16;
    final rh = (page.height - top - 24) / perPage;
    final leftCount = math.min(days, perPage);
    for (var d = 1; d <= days; d++) {
      final onLeft = d <= leftCount;
      final i = onLeft ? d - 1 : d - perPage - 1;
      final x0 = onLeft ? 0.0 : page.width + 1;
      _monthRow(cv, DateTime(year, month, d),
          Rect.fromLTWH(x0 + 14, top + 12 + i * rh, page.width - 28, rh));
    }
    // What is left of the right page is the month's notes.
    final rightDays = days - leftCount;
    final notesTop = top + 12 + rightDays * rh;
    _notesArea(cv,
        Rect.fromLTRB(page.width + 1 + 14, notesTop, page.width * 2 + 1 - 14, page.height - 12),
        source.note('month-$year-${month.toString().padLeft(2, '0')}-01'));
  }

  /// Draws a week's or month's picture on the spread just begun and returns
  /// how much height it takes from the pages (the strip), or 0 (watermark).
  double _art(_Cv cv, ExportArt? art) {
    if (art == null || !_look.showArt) return 0;
    final img = _image('art${art.jpeg.length}${art.jpeg.hashCode}', art.jpeg);
    if (img == null) return 0;
    if (art.style == ThemeStyle.watermark) {
      _cover(cv, img, art.aspect, Rect.fromLTWH(0, 0, _w, page.height), 0.10);
      return 0;
    }
    final total = themeStripHeight(page.height);
    final r = Rect.fromLTWH(themeStripInset, themeStripInset, _w - 2 * themeStripInset,
        total - themeStripInset - (themeStripInset - 6));
    _cover(cv, img, art.aspect, r, 1);
    cv.rect(r, fill: _look.paper ?? const Color(0xFFFFFFFF), fillOpacity: 0.14);
    cv.rect(r, stroke: _rule, radius: 3, strokeWidth: 1);
    return total;
  }

  /// [img] cropped to fill [r], at [opacity].
  void _cover(_Cv cv, PdfImage img, double aspect, Rect r, double opacity) {
    final w = math.max(r.width, r.height * aspect);
    final h = w / aspect;
    final at = Rect.fromCenter(center: r.center, width: w, height: h);
    cv.save();
    cv.clip(r);
    if (opacity < 1) cv.g.setGraphicState(PdfGraphicState(opacity: opacity));
    cv.image(img, at);
    cv.restore();
  }

  /// A year: twelve small months, six on each page.
  void addYear(int year) {
    final cv = _begin('$year');
    for (var m = 1; m <= 12; m++) {
      final i = (m - 1) % 6;
      final x0 = m <= 6 ? 0.0 : page.width + 1;
      final cw = (page.width - 20) / 2, ch = (page.height - 20) / 3;
      _miniMonth(
          cv, DateTime(year, m), Rect.fromLTWH(x0 + 10 + (i % 2) * cw, 10 + (i ~/ 2) * ch, cw, ch));
    }
  }

  /// The notes pages, two to a spread.
  void addNotes() {
    final pages = source.pages;
    for (var i = 0; i < pages.length; i += 2) {
      final cv = _begin('Notes, pages ${i + 1}${i + 1 < pages.length ? '–${i + 2}' : ''}');
      for (var j = 0; j < 2 && i + j < pages.length; j++) {
        _notePage(cv, Rect.fromLTWH(j == 0 ? 0 : page.width + 1, 0, page.width, page.height),
            pages[i + j], i + j + 1);
      }
    }
  }

  // --- Week ------------------------------------------------------------------

  void _daySection(
    _Cv cv,
    Rect box, {
    required String key,
    required String title,
    String? label,
    DateTime? date,
    bool weekend = false,
  }) {
    final tint = date == null || !_look.dayTint ? null : source.dayColor(date);
    final inner = Rect.fromLTRB(box.left + 14, box.top + 3, box.right - 14, box.bottom - 3);
    const headH = 29.0;
    final textColor = weekend ? _muted : _ink;
    final wash = _look.weekdayWash;
    cv.save();
    cv.clip(box);
    if (tint != null) {
      final c = Color(tint);
      cv.rect(inner, fill: c, fillOpacity: 0.3, radius: 4);
      cv.rect(Rect.fromLTWH(inner.left, inner.top, inner.width, headH),
          fill: c, radius: 4);
    } else if (wash != null && date != null) {
      cv.rect(Rect.fromLTWH(inner.left, inner.top, inner.width, headH),
          fill: wash[date.weekday - 1], radius: 4);
    }
    final padded = tint != null || (wash != null && date != null);
    var x = inner.left + (padded ? 6 : 0);
    if (label != null) {
      final ns = _look.dayNumberSize;
      cv.text(label, x, inner.top + 22 + (ns - 22) * 0.4, size: ns, color: textColor, thin: true);
      x += cv.measure(label, ns, thin: true) + 8;
    }
    cv.text(title, x, inner.top + 21, size: 12, color: textColor, spacing: 1.2);
    final headY = inner.top + headH;
    final accent = _look.accent;
    cv.line(Offset(inner.left, headY), Offset(inner.right, headY),
        accent ?? _rule, accent == null ? 1 : 1.6);
    if (_look.doubleRule) {
      cv.line(Offset(inner.left, headY + 2.5), Offset(inner.right, headY + 2.5), _rule, 0.6);
    }
    final tape = _look.tape;
    if (tape != null && date != null) {
      _tape(cv, Offset(inner.right - 46, inner.top + 6), tape[date.weekday - 1]);
    }
    if (_look.corners) {
      for (final d in [
        ...headerBells(Offset(inner.right - 82, headY - 20)),
        ...hollySprig(Offset(inner.right - 42, headY - 9)),
      ]) {
        cv.polygon(d.points, d.color, d.alpha);
      }
    }
    final sprig = _look.sprig;
    if (sprig != null) _sprig(cv, Offset(inner.right - 70, headY - 7), sprig);

    final body = Rect.fromLTRB(inner.left, inner.top + headH, inner.right, inner.bottom);
    _ruledLines(cv, body);
    var line = 0;
    if (date != null) {
      final events = source.events(date);
      final maxLines = math.max(0, (body.height * 0.6 / _lineHeight).floor());
      // Each event takes a line, and a second one for where, with whom and
      // in which calendar when it has any of that.
      final details = [for (final e in events) _details(e)];
      var used = 0, count = 0;
      for (var i = 0; i < events.length; i++) {
        final n = details[i].isEmpty ? 1 : 2;
        if (used + n > maxLines) break;
        used += n;
        count++;
      }
      var over = count < events.length;
      if (over && used >= maxLines && count > 0) {
        // Make room for the "+N more" line.
        count--;
        used -= details[count].isEmpty ? 1 : 2;
      }
      for (var i = 0; i < count; i++) {
        final e = events[i];
        final base = body.top + line * _lineHeight + 19;
        final time = e.isAllDay ? tr('All day') : timeOf(e.start);
        cv.text(time, body.left, base, size: 12, color: _muted);
        final cal = source.calendar?.call(e.calendarId)?.color;
        if (cal != null) {
          cv.rect(Rect.fromLTWH(body.left + 45, base - 11, 3, 14), fill: cal);
        }
        cv.text(cv.fit(e.title.isEmpty ? '(No title)' : e.title, 14, body.width - 52),
            body.left + 52, base,
            size: 14, color: _ink);
        line++;
        if (details[i].isNotEmpty) {
          cv.text(cv.fit(details[i], 11, body.width - 52), body.left + 52,
              body.top + line * _lineHeight + 17,
              size: 11, color: _muted);
          line++;
        }
      }
      over = count < events.length;
      if (over && maxLines > 0) {
        cv.text('+${events.length - count} more', body.left,
            body.top + line * _lineHeight + 19,
            size: 12, color: _muted);
        line++;
      }
    }
    _text(cv, body, source.note(key), firstLine: line);
    cv.restore();

    // Photos and handwriting cover the whole section.
    _photos(cv, box, key);
    _ink_(cv, box, key);
  }

  /// "Work · Room 4 · with Anna, Ben": the calendar, the place and the guests.
  String _details(CalendarEvent e) {
    final parts = <String>[];
    final cal = source.calendar?.call(e.calendarId)?.name;
    if (cal != null && cal.isNotEmpty) parts.add(cal);
    final loc = e.location?.trim();
    if (loc != null && loc.isNotEmpty) parts.add(loc.split('\n').first);
    final who = [
      for (final a in e.attendees)
        if ((a.name ?? '').trim().isNotEmpty) a.name!.trim() else if (a.email.isNotEmpty) a.email,
    ];
    if (who.isNotEmpty) {
      parts.add('with ${who.length > 3 ? '${who.take(3).join(', ')} +${who.length - 3}' : who.join(', ')}');
    }
    return parts.join('  ·  ');
  }

  void _ruledLines(_Cv cv, Rect body) {
    for (var y = body.top + _lineHeight; y < body.bottom; y += _lineHeight) {
      _hrule(cv, Offset(body.left, y), body.right, 0.7);
    }
  }

  /// A horizontal rule from [a] to [right]: a line, or dots in the dotted style.
  void _hrule(_Cv cv, Offset a, double right, double width) {
    if (_look.rules == RuleKind.lines) {
      cv.line(a, Offset(right, a.dy), _rule, width);
      return;
    }
    for (var x = a.dx; x <= right; x += 7) {
      cv.polygon(_circle(Offset(x, a.dy), 0.9), _rule, 1);
    }
  }

  /// A strip of translucent washi tape centred on [c], slightly turned.
  void _tape(_Cv cv, Offset c, Color color) {
    const w = 44.0, h = 13.0, a = -0.07;
    final ca = math.cos(a), sa = math.sin(a);
    Offset at(double x, double y) => c + Offset(x * ca - y * sa, x * sa + y * ca);
    // Torn short edges: a few zigzag points on each end.
    final pts = <Offset>[at(-w / 2, -h / 2), at(w / 2, -h / 2)];
    for (var i = 0; i <= 4; i++) {
      pts.add(at(w / 2 + (i.isEven ? 0 : 1.6), -h / 2 + h * i / 4));
    }
    pts.add(at(-w / 2, h / 2));
    for (var i = 4; i >= 0; i--) {
      pts.add(at(-w / 2 - (i.isEven ? 0 : 1.6), -h / 2 + h * i / 4));
    }
    cv.polygon(pts, color, 0.6);
  }

  /// A small sprig: a thin stem running left with leaves in pairs.
  void _sprig(_Cv cv, Offset tip, Color color) {
    const len = 56.0;
    cv.line(tip, tip + const Offset(len, 0), color, 0.8);
    for (var i = 0; i < 4; i++) {
      final x = tip.dx + 8 + i * 12.0;
      _leaf(cv, Offset(x, tip.dy), -0.7, 11, color);
      _leaf(cv, Offset(x + 5, tip.dy), 0.7, 11, color);
    }
    _leaf(cv, tip + const Offset(len, 0), 0, 11, color);
  }

  /// A leaf from [base], [len] long, pointing at [angle] (0 = right).
  void _leaf(_Cv cv, Offset base, double angle, double len, Color color) {
    final ca = math.cos(angle), sa = math.sin(angle);
    final pts = <Offset>[];
    for (var i = 0; i <= 8; i++) {
      final t = i / 8;
      pts.add(Offset(t * len, -math.sin(t * math.pi) * len * 0.28));
    }
    for (var i = 7; i > 0; i--) {
      final t = i / 8;
      pts.add(Offset(t * len, math.sin(t * math.pi) * len * 0.28));
    }
    cv.polygon([for (final p in pts) base + Offset(p.dx * ca - p.dy * sa, p.dx * sa + p.dy * ca)],
        color, 0.85);
  }

  /// ISO week number of [d].
  static int _isoWeek(DateTime d) {
    final thursday = DateTime.utc(d.year, d.month, d.day + 4 - d.weekday);
    final jan1 = DateTime.utc(thursday.year);
    return (thursday.difference(jan1).inDays ~/ 7) + 1;
  }

  /// Wrapped typed text on the ruled lines of [area], from line [firstLine].
  void _text(_Cv cv, Rect area, String text, {int firstLine = 0}) {
    if (text.isEmpty) return;
    var line = firstLine;
    for (final l in cv.wrap(text, 16, area.width)) {
      final base = area.top + line * _lineHeight + 19;
      if (base - 19 > area.bottom) break;
      if (l.isNotEmpty) cv.text(l, area.left, base, size: 16, color: _ink);
      line++;
    }
  }

  // --- Photos and ink -------------------------------------------------------------

  PdfImage? _image(String id, Uint8List jpeg) => _images.putIfAbsent(id, () {
        try {
          return PdfImage.jpeg(_doc, image: jpeg);
        } catch (_) {
          return null; // not a JPEG we can embed: leave the photo out
        }
      });

  void _photos(_Cv cv, Rect box, String key) {
    for (final (p, jpeg) in source.photos(key)) {
      final img = _image(p.id, jpeg);
      if (img == null) continue;
      const b = photoBorder;
      final w = p.width * box.width;
      final h = (w - 2 * b) / p.aspect + 2 * b;
      final centre = Offset(box.left + p.x * box.width, box.top + p.y * box.height);
      // Draw around the photo's centre, turned.
      final g = cv.g;
      g.saveContext();
      g.setTransform(Matrix4.identity()
        ..translateByDouble(cv.px(centre.dx), cv.py(centre.dy), 0, 1)
        ..rotateZ(-p.rotation));
      final lc = _Cv(this, g, cv.k, 0, 0, 0);
      final r = Rect.fromLTWH(-w / 2, -h / 2, w, h);
      lc.rect(r.shift(const Offset(1.2, 2.2)), fill: const Color(0xFF000000), fillOpacity: 0.2);
      lc.rect(r, fill: const Color(0xFFFDFCF8));
      lc.image(img, r.deflate(b));
      g.restoreContext();
    }
  }

  void _ink_(_Cv cv, Rect box, String key) {
    final strokes = source.ink(key);
    if (strokes.isEmpty) return;
    final zoom = inkZoom(strokes, box.size);
    cv.save();
    cv.clip(box);
    // Highlighter goes beneath everything else, as on screen.
    for (final pass in [true, false]) {
      for (final s in strokes) {
        if (s.tool.under != pass || s.points.isEmpty) continue;
        cv.polygon(_outline(s, box.topLeft, zoom), InkPalette.resolveFor(s.color, dark: false),
            s.tool.opacity);
      }
    }
    cv.restore();
  }

  /// The filled shape of a stroke, with round ends, as a polygon.
  List<Offset> _outline(InkStroke s, Offset origin, double zoom) {
    final (c, thick) = s.skeleton;
    final half = [for (final h in thick) h * zoom];
    final pts = [for (final p in c) p * zoom + origin];
    final n = pts.length;
    if (n < 2) return _circle(pts.first, math.max(half.first, 0.4));
    final left = <Offset>[], right = <Offset>[];
    for (var i = 0; i < n; i++) {
      final a = pts[math.max(0, i - 1)], b = pts[math.min(n - 1, i + 1)];
      var d = b - a;
      if (d == Offset.zero) d = const Offset(1, 0);
      final nrm = Offset(-d.dy, d.dx) / d.distance;
      left.add(pts[i] + nrm * half[i]);
      right.add(pts[i] - nrm * half[i]);
    }
    // Round the two ends with half-circles.
    List<Offset> cap(Offset centre, Offset from, double r) {
      final a0 = math.atan2(from.dy - centre.dy, from.dx - centre.dx);
      return [
        for (var i = 1; i < 8; i++)
          centre + Offset(math.cos(a0 + math.pi * i / 8), math.sin(a0 + math.pi * i / 8)) * r,
      ];
    }

    return [
      ...left,
      ...cap(pts.last, left.last, half.last),
      ...right.reversed,
      ...cap(pts.first, right.first, half.first),
    ];
  }

  List<Offset> _circle(Offset c, double r) => [
        for (var i = 0; i < 12; i++)
          c + Offset(math.cos(i * math.pi / 6), math.sin(i * math.pi / 6)) * r,
      ];

  // --- Month and year ---------------------------------------------------------------

  void _monthRow(_Cv cv, DateTime date, Rect row) {
    final tint = _look.dayTint ? source.dayColor(date) : null;
    if (tint != null) cv.rect(row, fill: Color(tint), fillOpacity: 0.6);
    if (date.weekday == DateTime.monday && date.day != 1) {
      cv.line(row.topLeft, row.topRight, _muted, 0.8);
    }
    _hrule(cv, row.bottomLeft, row.right, 0.8);
    final weekend = date.weekday >= DateTime.saturday;
    final base = row.center.dy + 4;
    final n = '${date.day}';
    cv.text(n, row.left + (24 - cv.measure(n, 12, thin: true)) / 2, base,
        size: 12, color: weekend ? _muted : _ink, thin: true);
    final letter = dayNames[date.weekday - 1][0];
    cv.text(letter, row.left + 24 + (20 - cv.measure(letter, 10)) / 2, base,
        size: 10, color: _muted);

    // Events side by side on the one line, cut off where they run out of room.
    var x = row.left + 24 + 20 + 6;
    final end = row.right - 4;
    final events = source.events(date);
    for (var i = 0; i < events.length && x < end; i++) {
      final e = events[i];
      if (i > 0) {
        cv.text('  ·  ', x, base, size: 11, color: _muted);
        x += cv.measure('  ·  ', 11);
      }
      if (!e.isAllDay) {
        final t =
            '${e.start.hour.toString().padLeft(2, '0')}:${e.start.minute.toString().padLeft(2, '0')} ';
        cv.text(t, x, base, size: 11, color: _muted);
        x += cv.measure(t, 11);
      }
      final title = cv.fit(e.title.isEmpty ? '(No title)' : e.title, 11, end - x);
      cv.text(title, x, base, size: 11, color: _ink);
      x += cv.measure(title, 11);
    }
  }

  void _notesArea(_Cv cv, Rect area, String note) {
    cv.text(tr('NOTES'), area.left, area.top + 16, size: 12, color: _muted, spacing: 1.2);
    final body = Rect.fromLTRB(area.left, area.top + 22, area.right, area.bottom);
    cv.save();
    cv.clip(body);
    _ruledLines(cv, body);
    _text(cv, body, note);
    cv.restore();
  }

  void _miniMonth(_Cv cv, DateTime month, Rect cell) {
    final inner = Rect.fromLTRB(cell.left + 6, cell.top + 4, cell.right - 6, cell.bottom - 4);
    final dayW = inner.width / 7;
    final font = (dayW * 0.5).clamp(7.0, 12.0);
    final titleSize = (font + 3).clamp(10.0, 15.0);
    cv.text(monthNames[month.month - 1], inner.left, inner.top + titleSize, size: titleSize, color: _ink, thin: true);
    final lettersTop = inner.top + titleSize * 1.25 + 2;
    for (var i = 0; i < 7; i++) {
      final l = dayNames[i][0];
      cv.text(l, inner.left + i * dayW + (dayW - cv.measure(l, font - 1)) / 2,
          lettersTop + font - 1, size: font - 1, color: _muted);
    }
    final gridTop = lettersTop + font * 1.2;
    final rowH = (inner.bottom - gridTop) / 6;
    final days = DateTime(month.year, month.month + 1, 0).day;
    final offset = month.weekday - DateTime.monday;
    for (var w = 0; w < 6; w++) {
      for (var d = 0; d < 7; d++) {
        final day = w * 7 + d - offset + 1;
        if (day < 1 || day > days) continue;
        final date = DateTime(month.year, month.month, day);
        final r = Rect.fromLTWH(inner.left + d * dayW + 0.5, gridTop + w * rowH + 0.5, dayW - 1, rowH - 1);
        final tint = _look.dayTint ? source.dayColor(date) : null;
        if (tint != null) cv.rect(r, fill: Color(tint), fillOpacity: 0.7, radius: 3);
        final bold = source.events(date).isNotEmpty;
        final weekend = date.weekday >= DateTime.saturday;
        final t = '$day';
        cv.text(t, r.center.dx - cv.measure(t, font, thin: !bold) / 2,
            r.center.dy + font * 0.35,
            size: font, color: weekend ? _muted : _ink, thin: !bold);
      }
    }
  }

  // --- Notes pages ----------------------------------------------------------------

  void _notePage(_Cv cv, Rect box, NotePage page, int number) {
    const top = 14.0;
    final rows = [
      for (var y = box.top + top + _lineHeight; y < box.bottom - 24; y += _lineHeight) y,
    ];
    cv.save();
    cv.clip(box);
    if (rows.isNotEmpty) {
      switch (page.paper) {
        case Paper.blank:
          break;
        case Paper.lined:
          for (final y in rows) {
            cv.line(Offset(box.left + 14, y), Offset(box.right - 14, y), _rule, 0.7);
          }
        case Paper.grid:
          for (final y in rows) {
            cv.line(Offset(box.left + 14, y), Offset(box.right - 14, y), _rule, 0.7);
          }
          for (var x = box.left + 14; x <= box.right - 14; x += _lineHeight) {
            cv.line(Offset(x, box.top + top), Offset(x, rows.last), _rule, 0.7);
          }
        case Paper.dotted:
          for (final y in rows) {
            for (var x = box.left + 14; x <= box.right - 14; x += _lineHeight) {
              cv.polygon([
                for (var i = 0; i < 8; i++)
                  Offset(x, y) + Offset(math.cos(i * math.pi / 4), math.sin(i * math.pi / 4)) * 1.1,
              ], _muted, 0.8);
            }
          }
      }
    }
    _text(cv, Rect.fromLTRB(box.left + 20, box.top + top, box.right - 20, box.bottom - 36),
        source.note(page.sectionKey));
    final n = '$number';
    cv.text(n, box.center.dx - cv.measure(n, 12) / 2, box.bottom - 16, size: 12, color: _muted);
    cv.restore();
    _photos(cv, box, page.sectionKey);
    _ink_(cv, box, page.sectionKey);
  }

}

PdfColor _pdf(Color c) => PdfColor(c.r, c.g, c.b);

/// Drawing in the book's own pixels (top-left origin, y down), mapped onto
/// a PDF page.
class _Cv {
  _Cv(this._owner, this.g, this.k, this.ox, this.oy, this.ph);

  final NotebookPdf _owner;
  final PdfGraphics g;

  /// PDF points per logical pixel.
  final double k;
  final double ox, oy, ph;

  double px(double x) => ox + x * k;
  double py(double y) => ph - (oy + y * k);

  PdfFont _f(bool thin) => thin ? _owner._thin : _owner._font;

  double measure(String s, double size, {bool thin = false}) =>
      _f(thin).stringMetrics(s).advanceWidth * size;

  void save() => g.saveContext();
  void restore() => g.restoreContext();

  /// Limits what is drawn until the matching [restore] to [r].
  void clip(Rect r) {
    g.drawRect(px(r.left), py(r.bottom), r.width * k, r.height * k);
    g.clipPath();
  }

  void rect(Rect r,
      {Color? fill, double fillOpacity = 1, Color? stroke, double strokeWidth = 1, double radius = 0}) {
    g.saveContext();
    if (fill != null && fillOpacity < 1) {
      g.setGraphicState(PdfGraphicState(opacity: fillOpacity));
    }
    if (fill != null) g.setFillColor(_pdf(fill));
    if (stroke != null) {
      g.setStrokeColor(_pdf(stroke));
      g.setLineWidth(strokeWidth * k);
    }
    final x = px(r.left), y = py(r.bottom), w = r.width * k, h = r.height * k;
    if (radius > 0) {
      g.drawRRect(x, y, w, h, radius * k, radius * k);
    } else {
      g.drawRect(x, y, w, h);
    }
    if (fill != null && stroke != null) {
      g.fillAndStrokePath();
    } else if (fill != null) {
      g.fillPath();
    } else if (stroke != null) {
      g.strokePath();
    }
    g.restoreContext();
  }

  void line(Offset a, Offset b, Color color, double width) {
    g.saveContext();
    g.setStrokeColor(_pdf(color));
    g.setLineWidth(width * k);
    g.drawLine(px(a.dx), py(a.dy), px(b.dx), py(b.dy));
    g.strokePath();
    g.restoreContext();
  }

  void text(String s, double x, double baseline,
      {required double size,
      required Color color,
      bool thin = false,
      double spacing = 0,
      double opacity = 1}) {
    if (s.isEmpty) return;
    if (opacity < 1) {
      g.saveContext();
      g.setGraphicState(PdfGraphicState(opacity: opacity));
    }
    g.setFillColor(_pdf(color));
    g.drawString(_f(thin), size * k, s, px(x), py(baseline),
        // Always set: character spacing otherwise carries over to later text.
        charSpace: spacing * k);
    if (opacity < 1) g.restoreContext();
  }

  void polygon(List<Offset> pts, Color color, double opacity) {
    if (pts.length < 3) return;
    g.saveContext();
    if (opacity < 1) g.setGraphicState(PdfGraphicState(opacity: opacity));
    g.setFillColor(_pdf(color));
    g.moveTo(px(pts.first.dx), py(pts.first.dy));
    for (final p in pts.skip(1)) {
      g.lineTo(px(p.dx), py(p.dy));
    }
    g.fillPath();
    g.restoreContext();
  }

  void image(PdfImage img, Rect r) =>
      g.drawImage(img, px(r.left), py(r.bottom), r.width * k, r.height * k);

  /// [s] cut with an ellipsis to fit [width].
  String fit(String s, double size, double width) {
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    if (measure(s, size) <= width) return s;
    var lo = 0, hi = s.length;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (measure('${s.substring(0, mid)}…', size) <= width) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return '${s.substring(0, lo)}…';
  }

  /// [text] broken into lines no wider than [width], keeping its own line
  /// breaks.
  List<String> wrap(String text, double size, double width) {
    final out = <String>[];
    for (final para in text.replaceAll('\r', '').split('\n')) {
      if (para.trim().isEmpty) {
        out.add('');
        continue;
      }
      var line = '';
      for (final word in para.split(' ')) {
        final next = line.isEmpty ? word : '$line $word';
        if (measure(next, size) <= width) {
          line = next;
          continue;
        }
        if (line.isNotEmpty) out.add(line);
        line = word;
        // A word wider than the page is broken wherever it fits.
        while (measure(line, size) > width && line.length > 1) {
          var cut = line.length - 1;
          while (cut > 1 && measure(line.substring(0, cut), size) > width) {
            cut--;
          }
          out.add(line.substring(0, cut));
          line = line.substring(cut);
        }
      }
      out.add(line);
    }
    return out;
  }
}

/// Whole calendar days from [from] to [to] (their dates, not their times):
/// a day with a clock change has 23 or 25 hours, so `difference(...).inDays`
/// of two local midnights a week apart can give 6.
int calendarDaysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;
