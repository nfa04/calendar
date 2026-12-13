import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'export/export_style.dart';

/// The small drawn touches of a page style on a day's heading: a second
/// hairline, washi tape, a sprig. Paints nothing for plain looks.
class HeaderDecoPainter extends CustomPainter {
  const HeaderDecoPainter(this.look, this.weekday, {this.dark = false});

  /// On dark paper the colours are toned down.
  final bool dark;

  Color _tone(Color c) => dark ? Color.lerp(c, const Color(0xFF1B1B1E), 0.35)! : c;
  final ExportLook look;

  /// 1 = Monday … 7 = Sunday.
  final int weekday;

  static bool wants(ExportLook l) => l.doubleRule || l.tape != null || l.sprig != null || l.corners;

  @override
  void paint(Canvas canvas, Size size) {
    if (look.doubleRule) {
      final y = size.height + 2.5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y),
          Paint()..color = look.rule..strokeWidth = 0.6);
    }
    if (size.width < 260) return;
    final tape = look.tape;
    if (tape != null) {
      final c = Offset(size.width - 78, size.height / 2);
      const w = 44.0, h = 13.0, a = -0.07;
      final ca = math.cos(a), sa = math.sin(a);
      Offset at(double x, double y) => c + Offset(x * ca - y * sa, x * sa + y * ca);
      final pts = <Offset>[at(-w / 2, -h / 2), at(w / 2, -h / 2)];
      for (var i = 0; i <= 4; i++) {
        pts.add(at(w / 2 + (i.isEven ? 0 : 1.6), -h / 2 + h * i / 4));
      }
      pts.add(at(-w / 2, h / 2));
      for (var i = 4; i >= 0; i--) {
        pts.add(at(-w / 2 - (i.isEven ? 0 : 1.6), -h / 2 + h * i / 4));
      }
      canvas.drawPath(Path()..addPolygon(pts, true),
          Paint()..color = _tone(tape[weekday - 1]).withValues(alpha: 0.6));
    }
    if (look.corners) {
      for (final d in headerBells(Offset(size.width - 118, size.height - 20))) {
        canvas.drawPath(Path()..addPolygon(d.points, true),
            Paint()..color = _tone(d.color).withValues(alpha: d.alpha));
      }
    }
    final sprigColor = look.sprig;
    if (sprigColor != null) {
      final sprig = _tone(sprigColor);
      final tip = Offset(size.width - 100, size.height - 6);
      const len = 56.0;
      final line = Paint()..color = sprig..strokeWidth = 0.8;
      canvas.drawLine(tip, tip + const Offset(len, 0), line);
      for (var i = 0; i < 4; i++) {
        final x = tip.dx + 8 + i * 12.0;
        _leaf(canvas, Offset(x, tip.dy), -0.7, 11, sprig);
        _leaf(canvas, Offset(x + 5, tip.dy), 0.7, 11, sprig);
      }
      _leaf(canvas, tip + const Offset(len, 0), 0, 11, sprig);
    }
  }

  void _leaf(Canvas canvas, Offset base, double angle, double len, Color color) {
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
    canvas.drawPath(
        Path()
          ..addPolygon([
            for (final p in pts) base + Offset(p.dx * ca - p.dy * sa, p.dx * sa + p.dy * ca)
          ], true),
        Paint()..color = color.withValues(alpha: 0.85));
  }

  @override
  bool shouldRepaint(HeaderDecoPainter old) => old.look != look || old.weekday != weekday || old.dark != dark;
}

/// One filled shape of the corner art, in page pixels.
class DecoShape {
  const DecoShape(this.points, this.color, [this.alpha = 1]);
  final List<Offset> points;
  final Color color;
  final double alpha;
}

/// Mistletoe in the four corners of a [size] page, with a cluster of gold
/// bells on a red bow. Built from plain polygons so the
/// screen and the PDF export draw exactly the same thing.
List<DecoShape> christmasCorners(Size size, {double scale = 0.75}) {
  final out = <DecoShape>[];
  for (final top in [true, false]) {
    for (final left in [true, false]) {
      // The top left holds the first day's number, so it stays bare.
      if (top && left) continue;
      Offset at(Offset p) => Offset(
          left ? p.dx * scale : size.width - p.dx * scale,
          top ? p.dy * scale : size.height - p.dy * scale);
      // The mistletoe stays small, in the very corner, so it clears the
      // day numbers.
      final k = top ? 0.62 : 0.9;
      for (final d in _mistletoe()) {
        out.add(DecoShape([for (final p in d.points) at(p * k)], d.color, d.alpha));
      }
      // Bells hang from the top edge; at the bottom they hang from a bow
      // just above it (mirroring them would turn them upside down).
      for (final d in _bellCluster()) {
        out.add(DecoShape([
          for (final p in d.points)
            top
                ? at(p)
                : Offset(left ? (p.dx + 18) * scale : size.width - (p.dx + 18) * scale,
                    size.height - (34 - p.dy) * scale)
        ], d.color, d.alpha));
      }
    }
  }
  return out;
}

const _leafDark = Color(0xFF2E6B45);
const _leafLight = Color(0xFF4F9A63);
const _berry = Color(0xFFF7F3EA);
const _berryEdge = Color(0xFFB9C4A8);
const _gold = Color(0xFFD9A93A);
const _goldDark = Color(0xFFA9781C);
const _ribbon = Color(0xFFB3342F);

Offset _rot(Offset p, double a) =>
    Offset(p.dx * math.cos(a) - p.dy * math.sin(a), p.dx * math.sin(a) + p.dy * math.cos(a));

List<Offset> _ellipse(Offset c, double rx, double ry, double a, [int n = 14]) => [
      for (var i = 0; i < n; i++)
        c + _rot(Offset(rx * math.cos(2 * math.pi * i / n), ry * math.sin(2 * math.pi * i / n)), a)
    ];

/// The art for the top-left corner, with the corner at (0, 0).
List<DecoShape> _mistletoe() {
  final out = <DecoShape>[];
  // A paddle-shaped leaf from [base] pointing at [a].
  List<Offset> leaf(Offset base, double a, double len) => [
        for (var i = 0; i <= 10; i++)
          base + _rot(Offset(len * i / 10, -len * 0.2 * math.pow(math.sin(math.pi * i / 10), 0.7)), a),
        for (var i = 9; i > 0; i--)
          base + _rot(Offset(len * i / 10, len * 0.2 * math.pow(math.sin(math.pi * i / 10), 0.7)), a),
      ];

  const diag = math.pi / 4;
  // The stem along the diagonal, then forks with a leaf pair each.
  out.add(DecoShape([const Offset(3.5, 4.5), const Offset(4.5, 3.5), const Offset(50, 49), const Offset(49, 50)], _leafDark));
  var i = 0;
  for (final d in [10.0, 24.0, 38.0]) {
    final b = Offset(d, d) * 1.0 + const Offset(4, 4);
    final len = 20.0 - i * 2;
    out.add(DecoShape(leaf(b, diag - 0.75, len), i.isEven ? _leafDark : _leafLight, 0.95));
    out.add(DecoShape(leaf(b, diag + 0.75, len), i.isEven ? _leafLight : _leafDark, 0.95));
    i++;
  }
  out.add(DecoShape(leaf(const Offset(50, 50), diag, 14), _leafLight, 0.95));
  // Berries where the stem forks.
  for (final c in const [Offset(18, 18), Offset(24, 15), Offset(15, 25)]) {
    out.add(DecoShape(_ellipse(c, 4.2, 4.2, 0), _berryEdge));
    out.add(DecoShape(_ellipse(c, 3.3, 3.3, 0), _berry));
  }
  return out;
}

/// A gold bell hanging from [top], [s] tall, swung by [swing] radians.
List<DecoShape> _bell(Offset top, double swing, double s) {
  Offset p(double x, double y) => top + _rot(Offset(x * s, y * s), swing);
  final prof = <(double, double)>[
    for (var k = 0; k <= 8; k++) (0.5 * (0.32 + 0.68 * math.pow(k / 8, 2.2)), 0.95 * k / 8)
  ];
  return [
    DecoShape([
      for (final q in prof) p(q.$1, q.$2),
      for (final q in prof.reversed) p(-q.$1, q.$2),
    ], _gold),
    // A highlight on the left, the lip and the clapper.
    DecoShape([p(-0.2, 0.15), p(-0.12, 0.15), p(-0.26, 0.8), p(-0.34, 0.8)],
        const Color(0xFFF2D77E), 0.8),
    DecoShape(_ellipse(p(0, 0.95), 0.52 * s, 0.07 * s, swing), _goldDark),
    DecoShape(_ellipse(p(0, 1.08), 0.11 * s, 0.11 * s, 0), _goldDark),
    DecoShape(_ellipse(top, 0.07 * s, 0.07 * s, 0, 8), _goldDark),
  ];
}

/// A red bow with four bells hanging from it, about 45 wide.
List<DecoShape> _bellCluster() {
  const bow = Offset(66, 5);
  return [
    DecoShape([bow, bow + const Offset(-9, -4), bow + const Offset(-9, 5)], _ribbon),
    DecoShape([bow, bow + const Offset(9, -4), bow + const Offset(9, 5)], _ribbon),
    DecoShape(_ellipse(bow, 2.4, 2.4, 0, 10), const Color(0xFF8E2420)),
    ..._bell(const Offset(49, 8), 0.32, 11),
    ..._bell(const Offset(59, 8), 0.16, 17),
    ..._bell(const Offset(73, 8), -0.16, 14),
    ..._bell(const Offset(84, 8), -0.3, 10),
  ];
}

/// Two small bells for a day's heading, hanging from a bow; [at] is where
/// the bow sits.
List<DecoShape> headerBells(Offset at) => [
      DecoShape([at, at + const Offset(-4, -2), at + const Offset(-4, 2)], _ribbon),
      DecoShape([at, at + const Offset(4, -2), at + const Offset(4, 2)], _ribbon),
      ..._bell(at + const Offset(-5, 1), 0.25, 9),
      ..._bell(at + const Offset(5, 1), -0.25, 7),
    ];

/// Paints the corner art of [look], if it has any.
class CornerArtPainter extends CustomPainter {
  const CornerArtPainter(this.look, {this.dark = false});
  final ExportLook look;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (!look.corners) return;
    for (final s in christmasCorners(size)) {
      final c = dark ? Color.lerp(s.color, const Color(0xFF1B1B1E), 0.3)! : s.color;
      canvas.drawPath(Path()..addPolygon(s.points, true),
          Paint()..color = c.withValues(alpha: s.alpha));
    }
  }

  @override
  bool shouldRepaint(CornerArtPainter old) => old.look != look || old.dark != dark;
}
