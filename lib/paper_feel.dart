part of 'week_spread.dart';

/// Paper: a fine, even tooth plus short hairline fibres lying at random
/// angles, some of them curved. The same every time.
class _GrainPainter extends CustomPainter {
  const _GrainPainter({required this.dark});

  final bool dark;

  /// The drawn grain, per page size and brightness: worked out once and
  /// replayed for every page of that size, instead of placing thousands of
  /// dots and fibres again for each page built.
  static final _drawn = <(Size, bool), ui.Picture>{};

  @override
  void paint(Canvas canvas, Size size) {
    final key = (size, dark);
    var picture = _drawn[key];
    if (picture == null) {
      // A few sizes at most (pages, phone and tablet, while resizing).
      if (_drawn.length >= 6) {
        final oldest = _drawn.keys.first;
        _drawn.remove(oldest)!.dispose();
      }
      final recorder = ui.PictureRecorder();
      _draw(Canvas(recorder), size);
      picture = _drawn[key] = recorder.endRecording();
    }
    canvas.drawPicture(picture);
  }

  void _draw(Canvas canvas, Size size) {
    final colour = dark ? const Color(0xFFFFFFFF) : const Color(0xFF6B5A40);
    final k = dark ? 0.5 : 1.0;
    var seed = 12345;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    final area = size.width * size.height;

    // The tooth: many tiny, very light dots, in two strengths.
    final tooth = [<Offset>[], <Offset>[]];
    final nTooth = (area / 140).clamp(600, 12000).toInt();
    for (var i = 0; i < nTooth; i++) {
      tooth[i % 2].add(Offset(next() * size.width, next() * size.height));
    }
    for (var g = 0; g < 2; g++) {
      canvas.drawPoints(
          ui.PointMode.points,
          tooth[g],
          Paint()
            ..color = colour.withValues(alpha: (g == 0 ? 0.14 : 0.09) * k)
            ..strokeWidth = g == 0 ? 0.9 : 1.2);
    }

    // The fibres: thin, short, slightly bent, in two strengths.
    final fibres = [Path(), Path()];
    final nFibre = (area / 700).clamp(200, 5000).toInt();
    for (var i = 0; i < nFibre; i++) {
      final x = next() * size.width, y = next() * size.height;
      final angle = next() * math.pi;
      final len = 2 + next() * 6;
      final bend = (next() - 0.5) * len * 0.6;
      final dx = math.cos(angle) * len, dy = math.sin(angle) * len;
      fibres[i % 2]
        ..moveTo(x, y)
        ..quadraticBezierTo(
            x + dx / 2 - dy / len * bend, y + dy / 2 + dx / len * bend,
            x + dx, y + dy);
    }
    for (var g = 0; g < 2; g++) {
      canvas.drawPath(
          fibres[g],
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = g == 0 ? 0.5 : 0.7
            ..color = colour.withValues(alpha: (g == 0 ? 0.17 : 0.10) * k));
    }
  }

  @override
  bool shouldRepaint(_GrainPainter old) => old.dark != dark;
}

/// The stacked edges of the pages down both sides and along the bottom.
class _EdgesPainter extends CustomPainter {
  const _EdgesPainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final base = dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
    const alphas = [0.11, 0.075, 0.045];
    for (var i = 0; i < alphas.length; i++) {
      final p = Paint()
        ..color = base.withValues(alpha: dark ? alphas[i] * 0.6 : alphas[i])
        ..strokeWidth = 0.8;
      final d = 2.5 + i * 2.5;
      canvas.drawLine(Offset(d, 8), Offset(d, size.height - 8), p);
      canvas.drawLine(Offset(size.width - d, 8), Offset(size.width - d, size.height - 8), p);
      canvas.drawLine(Offset(10, size.height - d), Offset(size.width - 10, size.height - d), p);
    }
  }

  @override
  bool shouldRepaint(_EdgesPainter old) => old.dark != dark;
}
