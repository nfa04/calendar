import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'l10n.dart';

/// Lets the user pick any colour on a hue/saturation wheel plus a brightness
/// slider; null if cancelled.
Future<Color?> pickColorOnWheel(BuildContext context, Color initial) =>
    showDialog<Color>(
        context: context, builder: (_) => _ColorWheelDialog(initial: initial));

class _ColorWheelDialog extends StatefulWidget {
  const _ColorWheelDialog({required this.initial});
  final Color initial;

  @override
  State<_ColorWheelDialog> createState() => _ColorWheelDialogState();
}

class _ColorWheelDialogState extends State<_ColorWheelDialog> {
  static const double _size = 220;
  // A dark colour would open the wheel at no brightness (a black disc), so it
  // opens as bright as possible with the hue it has.
  late HSVColor _hsv = _openedAs(HSVColor.fromColor(widget.initial));

  static HSVColor _openedAs(HSVColor c) => c.value < 0.35 ? c.withValue(1) : c;

  void _pick(Offset local) {
    const r = _size / 2;
    final d = local - const Offset(r, r);
    final hue = (math.atan2(d.dy, d.dx) * 180 / math.pi + 360) % 360;
    final sat = (d.distance / r).clamp(0.0, 1.0);
    setState(() => _hsv = HSVColor.fromAHSV(1, hue, sat, _hsv.value));
  }

  @override
  Widget build(BuildContext context) {
    final color = _hsv.toColor();
    const r = _size / 2;
    final angle = _hsv.hue * math.pi / 180;
    final marker = Offset(r + math.cos(angle) * _hsv.saturation * r,
        r + math.sin(angle) * _hsv.saturation * r);
    return AlertDialog(
      title: Text(tr('Pick a color')),
      content: SizedBox(
        width: _size,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            GestureDetector(
              key: const ValueKey('color-wheel'),
              onPanStart: (d) => _pick(d.localPosition),
              onPanUpdate: (d) => _pick(d.localPosition),
              onTapDown: (d) => _pick(d.localPosition),
              child: SizedBox(
                width: _size,
                height: _size,
                child: Stack(children: [
                  CustomPaint(
                      size: const Size(_size, _size),
                      painter: _WheelPainter(_hsv.value)),
                  Positioned(
                    left: marker.dx - 9,
                    top: marker.dy - 9,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(blurRadius: 3, color: Colors.black54)
                        ],
                      ),
                    ),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            Slider(
              key: const ValueKey('color-brightness'),
              value: _hsv.value,
              onChanged: (v) => setState(() => _hsv = _hsv.withValue(v)),
            ),
            Container(
              height: 28,
              decoration: BoxDecoration(
                  color: color, borderRadius: BorderRadius.circular(8)),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Cancel'))),
        FilledButton(
            onPressed: () => Navigator.pop<Color>(context, color),
            child: Text(tr('Use'))),
      ],
    );
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.brightness);
  final double brightness;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: size.width / 2);
    canvas.drawCircle(
      center,
      size.width / 2,
      Paint()
        ..shader = SweepGradient(colors: [
          for (var h = 0; h <= 360; h += 60)
            HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor(),
        ]).createShader(rect),
    );
    canvas.drawCircle(
      center,
      size.width / 2,
      Paint()
        ..shader = const RadialGradient(
                colors: [Colors.white, Color(0x00FFFFFF)])
            .createShader(rect),
    );
    canvas.drawCircle(center, size.width / 2,
        Paint()..color = Colors.black.withValues(alpha: 1 - brightness));
  }

  @override
  bool shouldRepaint(covariant _WheelPainter old) =>
      old.brightness != brightness;
}
