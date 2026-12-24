import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'stroke.dart';

/// A transparent drawing surface. It shows [strokes] and turns pen input
/// into new strokes ([onStroke]), erasures ([onErase]) or, with the lasso,
/// moved strokes ([onReplace]); the owner keeps the list and rebuilds with
/// the result.
///
/// While [enabled], pen (and, if allowed, mouse and finger) pointers are
/// claimed at once, so text fields and scroll views beneath do not also
/// react to them. Fingers pass through unless [fingerDraws] is set.
class InkCanvas extends StatefulWidget {
  const InkCanvas({
    super.key,
    required this.strokes,
    required this.resolveColor,
    this.enabled = false,
    this.erasing = false,
    this.lassoing = false,
    this.tool = InkTool.pen,
    this.color = 0,
    this.width = 2,
    this.fingerDraws = false,
    this.eraserRadius = 9,
    this.zoom = 1,
    this.edge = Size.infinite,
    this.onStroke,
    this.onErase,
    this.onReplace,
    this.onDrawStart,
    this.onDrawSpeed,
    this.onDrawEnd,
  });

  /// The pen touched down to draw, moved (with its speed in logical pixels
  /// per second) and lifted. For feedback such as a scratching sound.
  final VoidCallback? onDrawStart, onDrawEnd;
  final ValueChanged<double>? onDrawSpeed;

  final List<InkStroke> strokes;

  /// Turns a stroke's [InkStroke.color] into what is painted (so ink can
  /// follow light and dark themes).
  final Color Function(int color) resolveColor;

  final bool enabled;

  /// Erase whole strokes instead of drawing. The pen's eraser end and a held
  /// barrel button erase regardless.
  final bool erasing;

  /// Circle strokes to select them; drag the selection to move it.
  final bool lassoing;

  final InkTool tool;
  final int color;
  final double width;
  final bool fingerDraws;
  final double eraserRadius;

  /// The scale this canvas is shown at (by a [FittedBox] around it, see
  /// [inkZoom]). Strokes and [width] are in its own, unscaled pixels; what is
  /// meant for the hand, such as [eraserRadius], keeps its size on screen.
  final double zoom;

  /// New strokes end at this right and bottom edge, see [InkStroke.trimmedTo].
  final Size edge;
  final ValueChanged<InkStroke>? onStroke;

  /// Strokes to remove: erased, or deleted from a lasso selection.
  final ValueChanged<List<InkStroke>>? onErase;

  /// Strokes replaced by changed copies, in the same order (moved, so far).
  final void Function(List<InkStroke> old, List<InkStroke> changed)? onReplace;

  @override
  State<InkCanvas> createState() => _InkCanvasState();
}

enum _Gesture { draw, erase, lasso, move }

class _InkCanvasState extends State<InkCanvas> {
  /// One pixel on the screen, in the canvas's own.
  double get _px => 1 / widget.zoom;

  final _live = _Ping();
  final _liveStroke = _LiveStroke();
  final _hidden = <InkStroke>{}; // erased during the current gesture
  _Gesture _gesture = _Gesture.draw;
  double? _lastPressure;

  /// The loop being drawn with the lasso.
  final _lasso = <Offset>[];

  /// Strokes picked with the lasso, in drawing order.
  List<InkStroke> _selected = const [];
  Offset _dragFrom = Offset.zero, _drag = Offset.zero;
  Offset _lastAt = Offset.zero;
  Duration _lastTime = Duration.zero;

  @override
  void dispose() {
    _live.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(InkCanvas old) {
    super.didUpdateWidget(old);
    if (!widget.enabled || !widget.lassoing) {
      _selected = const [];
      _lasso.clear();
    } else if (_selected.isNotEmpty) {
      // Drop what is gone (undone, erased elsewhere).
      final here = widget.strokes.toSet();
      _selected = [for (final s in _selected) if (here.contains(s)) s];
    }
  }

  bool _accepts(PointerDownEvent e) => switch (e.kind) {
        PointerDeviceKind.stylus ||
        PointerDeviceKind.invertedStylus ||
        PointerDeviceKind.mouse =>
          true,
        PointerDeviceKind.touch => widget.fingerDraws,
        _ => false,
      };

  double? _pressure(PointerEvent e, {bool first = false}) {
    if (e.kind != PointerDeviceKind.stylus) return null;
    final range = e.pressureMax - e.pressureMin;
    if (range <= 0) return null;
    final raw = ((e.pressure - e.pressureMin) / range).clamp(0.0, 1.0);
    _lastPressure = first || _lastPressure == null
        ? raw
        : _lastPressure! * 0.6 + raw * 0.4;
    return _lastPressure;
  }

  Rect? get _selectionBounds {
    if (_selected.isEmpty) return null;
    var r = _selected.first.bounds;
    for (final s in _selected.skip(1)) {
      r = r.expandToInclude(s.bounds);
    }
    return r;
  }

  void _down(PointerDownEvent e) {
    final barrel = e.kind == PointerDeviceKind.stylus &&
        (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0;
    final at = e.localPosition;
    _hidden.clear();
    if (widget.erasing || e.kind == PointerDeviceKind.invertedStylus || barrel) {
      _gesture = _Gesture.erase;
      _erase(at);
    } else if (widget.lassoing) {
      final sel = _selectionBounds;
      if (sel != null && sel.inflate(12 * _px).contains(at)) {
        _gesture = _Gesture.move;
        _dragFrom = at;
        _drag = Offset.zero;
      } else {
        _gesture = _Gesture.lasso;
        setState(() => _selected = const []);
        _lasso
          ..clear()
          ..add(at);
        _live.ping();
      }
    } else {
      _gesture = _Gesture.draw;
      _liveStroke
        ..points.clear()
        ..pressures.clear();
      _add(at, _pressure(e, first: true));
      _lastAt = at;
      _lastTime = e.timeStamp;
      widget.onDrawStart?.call();
    }
  }

  void _move(PointerMoveEvent e) {
    final at = e.localPosition;
    switch (_gesture) {
      case _Gesture.erase:
        _erase(at);
      case _Gesture.draw:
        _add(at, _pressure(e));
        final dt = (e.timeStamp - _lastTime).inMicroseconds;
        if (dt > 0 && widget.onDrawSpeed != null) {
          widget.onDrawSpeed!((at - _lastAt).distance / _px / dt * 1e6);
        }
        _lastAt = at;
        _lastTime = e.timeStamp;
      case _Gesture.lasso:
        if ((_lasso.last - at).distanceSquared >= 4 * _px * _px) {
          _lasso.add(at);
          _live.ping();
        }
      case _Gesture.move:
        // Keep the selection on the surface; ink outside would be cut off.
        final sel = _selectionBounds!, size = context.size ?? Size.zero;
        final d = at - _dragFrom;
        _drag = Offset(
          d.dx.clamp(math.min(0, -sel.left), math.max(0, size.width - sel.right)),
          d.dy.clamp(math.min(0, -sel.top), math.max(0, size.height - sel.bottom)),
        );
        _live.ping();
    }
  }

  void _add(Offset p, double? pressure) {
    final pts = _liveStroke.points;
    // Skip samples that would only add noise and bytes.
    if (pts.isNotEmpty && (pts.last - p).distanceSquared < 0.5 * _px * _px) return;
    pts.add(p);
    _liveStroke.pressures.add(pressure ?? -1);
    _live.ping();
  }

  void _erase(Offset at) {
    var changed = false;
    for (final s in widget.strokes) {
      if (!_hidden.contains(s) && s.touches(at, widget.eraserRadius * _px)) {
        _hidden.add(s);
        changed = true;
      }
    }
    if (changed) setState(() {});
  }

  void _up(PointerUpEvent e) {
    switch (_gesture) {
      case _Gesture.erase:
        final hit = _hidden.toList();
        _hidden.clear();
        if (hit.isNotEmpty) widget.onErase?.call(hit);
        setState(() {});
      case _Gesture.lasso:
        final loop = List.of(_lasso);
        _lasso.clear();
        final box = loop.length < 3
            ? Rect.zero
            : loop.skip(1).fold(Rect.fromPoints(loop.first, loop.first),
                (r, p) => r.expandToInclude(Rect.fromPoints(p, p)));
        setState(() {
          _selected = box.shortestSide < 6 * _px
              // A tap picks the stroke under it.
              ? [
                  for (final s in widget.strokes)
                    if (s.touches(loop.first, 6 * _px)) s
                ].reversed.take(1).toList()
              : [
                  for (final s in widget.strokes)
                    if (s.mostlyInside(loop)) s
                ];
        });
        _live.ping();
      case _Gesture.move:
        final d = _drag;
        _drag = Offset.zero;
        if (d != Offset.zero && _selected.isNotEmpty) {
          final old = _selected;
          final moved = [for (final s in old) s.translated(d)];
          setState(() => _selected = moved);
          widget.onReplace?.call(old, moved);
        }
        _live.ping();
      case _Gesture.draw:
        widget.onDrawEnd?.call();
        final pts = List<Offset>.of(_liveStroke.points);
        final raw = _liveStroke.pressures;
        final hasP = widget.tool.usesPressure &&
            raw.isNotEmpty &&
            raw.every((v) => v >= 0);
        final pr = hasP ? List<double>.of(raw) : null;
        _liveStroke.clear();
        if (pts.isEmpty) return;
        // Hand over a stroke the owner will now draw itself; the live copy
        // goes away in the same frame.
        widget.onStroke?.call(InkStroke(
            points: pts,
            pressures: pr,
            color: widget.color,
            width: widget.width,
            tool: widget.tool).trimmedTo(widget.edge));
        _live.ping();
    }
  }

  void _cancel() {
    if (_gesture == _Gesture.draw) widget.onDrawEnd?.call();
    _hidden.clear();
    _liveStroke.clear();
    _lasso.clear();
    _drag = Offset.zero;
    _live.ping();
    setState(() {});
  }

  void _deleteSelection() {
    final gone = _selected;
    setState(() => _selected = const []);
    widget.onErase?.call(gone);
  }

  @override
  Widget build(BuildContext context) {
    final picked = _selected.toSet();
    final visible = [
      for (final s in widget.strokes)
        if (!_hidden.contains(s) && !picked.contains(s)) s,
    ];
    final sel = _selectionBounds;
    return ClipRect(
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          fit: StackFit.expand,
          children: [
            // Finished ink: repainted only when the set of strokes changes.
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _InkPainter(
                      strokes: visible, resolve: widget.resolveColor),
                ),
              ),
            ),
            // What moves while the pen does: the stroke being drawn, the
            // lasso loop and the selection being dragged.
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _LivePainter(this),
                ),
              ),
            ),
            if (widget.enabled)
              RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: {
                  _PenRecognizer:
                      GestureRecognizerFactoryWithHandlers<_PenRecognizer>(
                    () => _PenRecognizer(),
                    (r) => r
                      ..accepts = _accepts
                      ..onDown = _down
                      ..onMove = _move
                      ..onUp = _up
                      ..onCancel = _cancel,
                  ),
                },
                child: const SizedBox.expand(),
              ),
            if (sel != null && widget.enabled)
              _DeleteButton(
                selection: sel,
                area: box.biggest,
                color: widget.resolveColor(0),
                size: _DeleteButton.onScreen * _px,
                onTap: _deleteSelection,
              ),
          ],
        ),
      ),
    );
  }
}

/// A small round button by the selection that deletes it.
class _DeleteButton extends StatelessWidget {
  const _DeleteButton({
    required this.selection,
    required this.area,
    required this.color,
    required this.size,
    required this.onTap,
  });

  final Rect selection;
  final Size area;
  final Color color;
  final VoidCallback onTap;

  final double size;
  static const onScreen = 30.0;

  @override
  Widget build(BuildContext context) {
    final left = (selection.right - size)
        .clamp(0.0, math.max(0.0, area.width - size))
        .toDouble();
    var top = selection.top - size - 4;
    if (top < 0) top = selection.bottom + 4;
    if (top + size > area.height) top = math.max(0.0, selection.top);
    return Positioned(
      left: left,
      top: top,
      width: size,
      height: size,
      child: Semantics(
        button: true,
        label: 'Delete selection',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: CustomPaint(painter: _BinPainter(color)),
        ),
      ),
    );
  }
}

/// A circle with a cross in it (drawn here so the package needs no icon font).
class _BinPainter extends CustomPainter {
  _BinPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero), r = size.shortestSide / 2 - 1;
    // A paper-coloured disc: dark ink means a light page and the other way.
    final paper = color.computeLuminance() > 0.5
        ? const Color(0xFF1E1E22)
        : const Color(0xFFFFFFFF);
    canvas.drawCircle(c, r, Paint()..color = paper);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(c, r, line..strokeWidth = 1.2);
    line.strokeWidth = 1.8;
    final k = r * 0.42;
    canvas.drawLine(c + Offset(-k, -k), c + Offset(k, k), line);
    canvas.drawLine(c + Offset(k, -k), c + Offset(-k, k), line);
  }

  @override
  bool shouldRepaint(_BinPainter old) => old.color != color;
}

class _Ping extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _LiveStroke {
  final points = <Offset>[];
  final pressures = <double>[];
  void clear() {
    points.clear();
    pressures.clear();
  }
}

/// Paints [strokes], highlighter first so it lies under the writing.
void _paintAll(Canvas canvas, Size size, Iterable<InkStroke> strokes,
    Color Function(int) resolve) {
  final view = Offset.zero & size;
  final paint = Paint()..isAntiAlias = true;
  for (final under in [true, false]) {
    for (final s in strokes) {
      if (s.tool.under != under || !s.bounds.overlaps(view)) continue;
      paint.color = resolve(s.color);
      s.paintOn(canvas, paint);
    }
  }
}

class _InkPainter extends CustomPainter {
  _InkPainter({required this.strokes, required this.resolve});

  final List<InkStroke> strokes;
  final Color Function(int) resolve;

  @override
  void paint(Canvas canvas, Size size) =>
      _paintAll(canvas, size, strokes, resolve);

  @override
  bool shouldRepaint(_InkPainter old) {
    if (old.strokes.length != strokes.length) return true;
    for (var i = 0; i < strokes.length; i++) {
      if (!identical(old.strokes[i], strokes[i])) return true;
    }
    // Colours may differ by theme.
    return strokes.isNotEmpty &&
        old.resolve(strokes.first.color) != resolve(strokes.first.color);
  }
}

class _LivePainter extends CustomPainter {
  _LivePainter(this.s) : super(repaint: s._live);

  final _InkCanvasState s;

  @override
  void paint(Canvas canvas, Size size) {
    final w = s.widget;
    final guide = w.resolveColor(0).withValues(alpha: 0.55);

    // The selection, where it is being dragged to, in a dashed frame.
    final sel = s._selectionBounds;
    if (sel != null) {
      canvas.save();
      canvas.translate(s._drag.dx, s._drag.dy);
      _paintAll(canvas, size, s._selected, w.resolveColor);
      canvas.restore();
      _dashed(canvas, Path()..addRect(sel.shift(s._drag).inflate(4 * s._px)), guide, s._px);
    }

    if (s._lasso.length > 1) {
      final p = Path()..addPolygon(s._lasso, true);
      canvas.drawPath(p, Paint()..color = guide.withValues(alpha: 0.06));
      _dashed(canvas, p, guide, s._px);
    }

    final live = s._liveStroke;
    if (live.points.isEmpty) return;
    final raw = live.pressures;
    final hasP = raw.every((v) => v >= 0);
    InkStroke(
      points: live.points,
      pressures: hasP ? raw : null,
      width: w.width,
      tool: w.tool,
    ).paintOn(canvas, Paint()..color = w.resolveColor(w.color)..isAntiAlias = true);
  }

  static void _dashed(Canvas canvas, Path path, Color color, double px) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 * px;
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9 * px) {
        canvas.drawPath(m.extractPath(d, math.min(d + 5 * px, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_LivePainter old) => true;
}

/// Claims a pointer the moment it lands, if it is one the canvas draws with.
class _PenRecognizer extends OneSequenceGestureRecognizer {
  bool Function(PointerDownEvent) accepts = (_) => true;
  void Function(PointerDownEvent) onDown = (_) {};
  void Function(PointerMoveEvent) onMove = (_) {};
  void Function(PointerUpEvent) onUp = (_) {};
  VoidCallback onCancel = () {};

  int? _active;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _active == null && accepts(event) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    _active = event.pointer;
    resolve(GestureDisposition.accepted);
    onDown(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _active) return;
    if (event is PointerMoveEvent) {
      onMove(event);
    } else if (event is PointerUpEvent) {
      _active = null;
      stopTrackingPointer(event.pointer);
      onUp(event);
    } else if (event is PointerCancelEvent) {
      _active = null;
      stopTrackingPointer(event.pointer);
      onCancel();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'pen';
}
