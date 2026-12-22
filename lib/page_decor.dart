import 'dart:math' as math;

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/foundation.dart' show ValueListenable;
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
      for (final d in hollySprig(Offset(size.width - 72, size.height - 9))) {
        canvas.drawPath(Path()..addPolygon(d.points, true),
            Paint()..color = _tone(d.color).withValues(alpha: d.alpha));
      }
    }
    if (look.corners) {
      for (final d in headerBells(Offset(size.width - 112, size.height - 20))) {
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

/// One filled shape of the Christmas art, in page pixels.
class DecoShape {
  const DecoShape(this.points, this.color, [this.alpha = 1]);
  final List<Offset> points;
  final Color color;
  final double alpha;
}

const _pineDark = Color(0xFF2E6B45);
const _pineLight = Color(0xFF55A06A);
const _holly = Color(0xFF285C3A);
const _hollyLight = Color(0xFF3F8250);
const _redBerry = Color(0xFFC0392B);
const _berry = Color(0xFFF7F3EA);
const _berryEdge = Color(0xFFB9C4A8);
const _gold = Color(0xFFD9A93A);
const _goldDark = Color(0xFFA9781C);
const _ribbon = Color(0xFFB3342F);
const _ribbonDark = Color(0xFF8E2420);

Offset _rot(Offset p, double a) =>
    Offset(p.dx * math.cos(a) - p.dy * math.sin(a), p.dx * math.sin(a) + p.dy * math.cos(a));

List<Offset> _ellipse(Offset c, double rx, double ry, double a, [int n = 14]) => [
      for (var i = 0; i < n; i++)
        c + _rot(Offset(rx * math.cos(2 * math.pi * i / n), ry * math.sin(2 * math.pi * i / n)), a)
    ];

/// A leaf from [base], [len] long, pointing at [a] (0 = right). [w] is its
/// half-width as a share of the length; [teeth] spikes it like holly.
List<Offset> _leafShape(Offset base, double a, double len, {double w = 0.2, int teeth = 0}) {
  const n = 24;
  double half(int i) {
    final t = i / n;
    var h = len * w * math.pow(math.sin(math.pi * t), 0.7);
    if (teeth > 0) {
      final f = (t * teeth) % 1.0;
      h *= 0.6 + 0.6 * (1 - (2 * f - 1).abs());
    }
    return h;
  }

  return [
    for (var i = 0; i <= n; i++) base + _rot(Offset(len * i / n, -half(i)), a),
    for (var i = n - 1; i > 0; i--) base + _rot(Offset(len * i / n, half(i)), a),
  ];
}

DecoShape _dot(Offset c, double r, Color color, [double alpha = 1]) =>
    DecoShape(_ellipse(c, r, r, 0, 12), color, alpha);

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

/// A red bow centred on [c], [s] wide each side, with two short tails.
List<DecoShape> _bow(Offset c, double s) => [
      DecoShape([c, c + Offset(-s, -s * 0.55), c + Offset(-s * 1.05, s * 0.5)], _ribbon),
      DecoShape([c, c + Offset(s, -s * 0.55), c + Offset(s * 1.05, s * 0.5)], _ribbon),
      DecoShape([c + Offset(-s * 0.2, 0), c + Offset(-s * 0.9, s * 1.9), c + Offset(-s * 0.2, s * 1.5)],
          _ribbonDark),
      DecoShape([c + Offset(s * 0.2, 0), c + Offset(s * 0.9, s * 1.9), c + Offset(s * 0.2, s * 1.5)],
          _ribbonDark),
      _dot(c, s * 0.32, _ribbonDark),
    ];

/// A little hanging mistletoe tuft: three paddle leaves and two white berries.
List<DecoShape> _mistletoe(Offset top) => [
      for (final (a, c) in [(-0.75, _pineDark), (0.75, _pineLight), (0.0, _pineDark)])
        DecoShape(_leafShape(top, math.pi / 2 + a, 10, w: 0.3), c, 0.95),
      for (final dx in const [-2.0, 2.0]) ...[
        _dot(top + Offset(dx, 6.5), 2.7, _berryEdge),
        _dot(top + Offset(dx, 6.5), 2.0, _berry),
      ],
    ];

/// A sprig of pine with berries, bells and mistletoe, [width] long, the
/// stem running along y = 0 and everything else hanging below or poking
/// above it.
List<DecoShape> _garland(double width, {List<double> clusters = const []}) {
  bool free(double x) => clusters.every((c) => (x - c).abs() > 48);
  double wave(double x) => 2.0 * math.sin(x / 38);
  final out = <DecoShape>[];
  for (var x = 0.0; x < width; x += 6) {
    final x2 = math.min(x + 6, width);
    out.add(DecoShape([
      Offset(x, wave(x) - 1),
      Offset(x2, wave(x2) - 1),
      Offset(x2, wave(x2) + 1),
      Offset(x, wave(x) + 1),
    ], _pineDark));
  }
  var i = 0;
  for (var x = 14.0; x < width - 10; x += 6.5) {
    final len = 7.0 + (i % 3) * 0.7;
    out.add(DecoShape(_leafShape(Offset(x, wave(x)), -0.7, len, w: 0.17),
        i.isEven ? _pineDark : _pineLight, 0.95));
    out.add(DecoShape(_leafShape(Offset(x, wave(x)), 0.7, len, w: 0.17),
        i.isEven ? _pineLight : _pineDark, 0.95));
    i++;
  }
  // Red berries in threes along the stem.
  for (var x = 38.0; x < width - 20; x += 52) {
    final y = wave(x);
    for (final o in const [Offset(0, 0), Offset(3.5, 1.8), Offset(-2.6, 2.6)]) {
      out.add(_dot(Offset(x, y) + o, 2.2, _redBerry));
      out.add(_dot(Offset(x, y) + o + const Offset(-0.6, -0.6), 0.7, Colors.white, 0.55));
    }
  }
  // Bells on small bows halfway between mistletoe tufts.
  final n = math.max(2, (width / 150).round());
  for (var k = 0; k < n; k++) {
    final x = (k + 0.5) * width / n;
    final top = Offset(x, wave(x) + 1);
    if (free(x)) {
      out.addAll(_bell(top + const Offset(0, 1), k.isEven ? 0.18 : -0.18, k.isEven ? 10 : 9));
      out.addAll(_bow(top, 3.5));
    }
    final mx = k * width / n;
    if (k > 0 && free(mx)) out.addAll(_mistletoe(Offset(mx, wave(mx) + 1)));
  }
  // A bigger bow at each end.
  for (final x in [12.0, width - 12]) {
    if (free(x)) out.addAll(_bow(Offset(x, wave(x)), 6));
  }
  // The cluster of four bells, hung from a bow, where [clusters] say.
  for (final c in clusters) {
    for (final d in _bellCluster()) {
      out.add(DecoShape([
        for (final q in d.points) Offset(c + (q.dx - 66) * 0.66, wave(c) + (q.dy - 5) * 0.66)
      ], d.color, d.alpha));
    }
  }
  return out;
}

/// A red bow with four bells hanging from it, in a 45 by 25 box whose bow is
/// at (66, 5).
List<DecoShape> _bellCluster() {
  const bow = Offset(66, 5);
  return [
    DecoShape([bow, bow + const Offset(-9, -4), bow + const Offset(-9, 5)], _ribbon),
    DecoShape([bow, bow + const Offset(9, -4), bow + const Offset(9, 5)], _ribbon),
    _dot(bow, 2.4, _ribbonDark),
    ..._bell(const Offset(49, 8), 0.32, 11),
    ..._bell(const Offset(59, 8), 0.16, 17),
    ..._bell(const Offset(73, 8), -0.16, 14),
    ..._bell(const Offset(84, 8), -0.3, 10),
  ];
}

/// Two small bells on a bow for a day's heading; [at] is where the bow sits.
List<DecoShape> headerBells(Offset at) => [
      DecoShape([at, at + const Offset(-4, -2), at + const Offset(-4, 2)], _ribbon),
      DecoShape([at, at + const Offset(4, -2), at + const Offset(4, 2)], _ribbon),
      ..._bell(at + const Offset(-5, 1), 0.25, 9),
      ..._bell(at + const Offset(5, 1), -0.25, 7),
    ];

/// A sprig of holly for a day's heading: two spiky leaves and three berries.
List<DecoShape> hollySprig(Offset c) => [
      DecoShape(_leafShape(c + const Offset(1, 0), -0.3, 21, w: 0.27, teeth: 3), _holly),
      DecoShape(_leafShape(c + const Offset(-1, 0), math.pi + 0.3, 21, w: 0.27, teeth: 3), _hollyLight),
      DecoShape([
        c + const Offset(1, 0),
        c + const Offset(19, -5.5),
        c + const Offset(19.4, -5),
        c + const Offset(1, 1),
      ], _hollyLight, 0.7),
      for (final o in const [Offset(-3.5, -1.5), Offset(3.5, -1.5), Offset(0, 3)]) ...[
        _dot(c + o, 3.6, _redBerry),
        _dot(c + o + const Offset(-1, -1), 1, Colors.white, 0.6),
      ],
    ];

/// Pine garlands with bells, bows and mistletoe along the top and the
/// bottom edge of a [size] page, which both the screen and the PDF export
/// draw from plain polygons. [scale] shrinks everything (for previews).
List<DecoShape> christmasCorners(Size size, {double scale = 1}) {
  final out = <DecoShape>[];
  final width = size.width / scale;
  for (final top in [true, false]) {
    final y0 = top ? 3.5 : size.height / scale - 17;
    // Bells cluster at the top right and in both bottom corners; the top
    // left stays clear of the first day's number.
    for (final d in _garland(width, clusters: top ? [width - 60] : [60, width - 60])) {
      out.add(DecoShape([for (final p in d.points) (p + Offset(0, y0)) * scale], d.color, d.alpha));
    }
  }
  return out;
}

/// Paints the corner art of [look], if it has any.
class CornerArtPainter extends CustomPainter {
  CornerArtPainter(this.look, {this.dark = false, this.scroll})
      : super(repaint: scroll);
  final ExportLook look;
  final bool dark;

  /// (pixels, maxScrollExtent) of scrolling content the art lies on.
  final ValueListenable<(double, double)>? scroll;

  @override
  void paint(Canvas canvas, Size size) {
    if (!look.corners) return;
    final (pixels, extent) = scroll?.value ?? (0.0, 0.0);
    canvas.save();
    canvas.translate(0, -pixels);
    for (final s in christmasCorners(Size(size.width, size.height + extent))) {
      final c = dark ? Color.lerp(s.color, const Color(0xFF1B1B1E), 0.3)! : s.color;
      canvas.drawPath(Path()..addPolygon(s.points, true),
          Paint()..color = c.withValues(alpha: s.alpha));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(CornerArtPainter old) =>
      old.look != look || old.dark != dark || old.scroll != scroll;
}
