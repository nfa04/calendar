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

  static bool wants(ExportLook l) => l.doubleRule || l.tape != null || l.sprig != null;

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
