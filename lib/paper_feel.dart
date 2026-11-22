part of 'week_spread.dart';

/// Faint speckle, like the fibres in a sheet of paper. The same every time.
class _GrainPainter extends CustomPainter {
  const _GrainPainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final colour = dark ? const Color(0xFFFFFFFF) : const Color(0xFF5A4A32);
    var seed = 12345;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    final n = (size.width * size.height / 1600).clamp(120, 1400).toInt();
    // Three strengths, batched so it stays cheap to draw.
    final groups = [
      (0.05, 1.1, <Offset>[]),
      (0.035, 0.8, <Offset>[]),
      (0.02, 1.5, <Offset>[]),
    ];
    for (var i = 0; i < n; i++) {
      groups[i % 3].$3.add(Offset(next() * size.width, next() * size.height));
    }
    for (final (alpha, width, points) in groups) {
      canvas.drawPoints(
          ui.PointMode.points,
          points,
          Paint()
            ..color = colour.withValues(alpha: dark ? alpha * 0.5 : alpha)
            ..strokeWidth = width
            ..strokeCap = StrokeCap.round);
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
