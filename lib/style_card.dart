import 'package:flutter/material.dart';

import 'export/export_style.dart';
import 'page_decor.dart';
import 'l10n.dart';

/// A small drawing of a page in one style, to pick it by.
class StyleCard extends StatelessWidget {
  const StyleCard({
    super.key,
    required this.style,
    required this.selected,
    required this.ink,
    required this.muted,
    required this.onTap,
  });

  final ExportStyle style;
  final bool selected;
  final Color ink, muted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final look = style.look;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          width: 84,
          child: Column(children: [
            Container(
              width: 84,
              height: 76,
              decoration: BoxDecoration(
                color: look.paper ?? const Color(0xFFFFFFFF),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                    color: selected ? ink : look.rule, width: selected ? 2 : 1),
              ),
              child: CustomPaint(painter: StylePreview(look)),
            ),
            const SizedBox(height: 4),
            Text(tr(style.label),
                style: TextStyle(
                    fontSize: 12,
                    color: selected ? ink : muted,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
          ]),
        ),
      ),
    );
  }
}

class StylePreview extends CustomPainter {
  StylePreview(this.look);
  final ExportLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final rule = Paint()
      ..color = look.rule
      ..strokeWidth = 1;
    final dot = Paint()..color = look.rule;
    final text = Paint()
      ..color = look.muted
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    const pad = 8.0;
    final wash = look.weekdayWash;
    final tape = look.tape;
    final accent = look.accent;
    final sprig = look.sprig;
    if (look.corners) {
      for (final d in christmasCorners(size, scale: 0.4)) {
        canvas.drawPath(Path()..addPolygon(d.points, true),
            Paint()..color = d.color.withValues(alpha: d.alpha));
      }
    }
    for (var i = 0; i < 3; i++) {
      final top = pad + i * 22.0;
      if (wash != null) {
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromLTWH(pad, top, size.width - 2 * pad, 8), const Radius.circular(2)),
            Paint()..color = wash[i * 2]);
      }
      canvas.drawLine(Offset(pad + 2, top + 4), Offset(pad + 12, top + 4),
          text..color = look.ink);
      if (tape != null) {
        canvas.drawRect(Rect.fromLTWH(size.width - pad - 22, top, 20, 6),
            Paint()..color = tape[i * 2].withValues(alpha: 0.7));
      }
      if (sprig != null) {
        canvas.drawLine(Offset(size.width - pad - 24, top + 8),
            Offset(size.width - pad, top + 8), Paint()..color = sprig..strokeWidth = 1.5);
      }
      if (accent != null) {
        canvas.drawLine(Offset(pad, top + 10), Offset(size.width - pad, top + 10),
            Paint()..color = accent..strokeWidth = 1.5);
      }
      for (final dy in [13.0, 20.0]) {
        if (look.rules == RuleKind.dots) {
          for (var x = pad; x < size.width - pad; x += 5) {
            canvas.drawCircle(Offset(x, top + dy), 0.7, dot);
          }
        } else {
          canvas.drawLine(Offset(pad, top + dy), Offset(size.width - pad, top + dy), rule);
        }
      }
    }
  }

  @override
  bool shouldRepaint(StylePreview old) => old.look != look;
}
