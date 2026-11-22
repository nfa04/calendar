import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Detects "zoom" intent without joining the gesture arena, so it never
/// competes with drawing or scrolling underneath it: a two-finger pinch,
/// a trackpad pinch, or Ctrl + mouse wheel. Each gesture fires at most once.
class ZoomGesture extends StatefulWidget {
  const ZoomGesture({
    super.key,
    required this.child,
    required this.onZoomOut,
    required this.onZoomIn,
  });

  final Widget child;
  final VoidCallback onZoomOut, onZoomIn;

  @override
  State<ZoomGesture> createState() => _ZoomGestureState();
}

class _ZoomGestureState extends State<ZoomGesture> {
  final _points = <int, Offset>{};
  double _startDistance = 0;
  bool _fired = false;
  double _wheel = 0;
  Duration _lastFire = Duration.zero;

  static const _outRatio = 0.78, _inRatio = 1.3;

  double get _distance {
    final p = _points.values.toList();
    return (p[0] - p[1]).distance;
  }

  void _fire(double ratio) {
    if (_fired) return;
    if (ratio < _outRatio) {
      _fired = true;
      widget.onZoomOut();
    } else if (ratio > _inRatio) {
      _fired = true;
      widget.onZoomIn();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _points[e.pointer] = e.position;
        if (_points.length == 2) {
          _startDistance = _distance;
          _fired = false;
        }
      },
      onPointerMove: (e) {
        if (!_points.containsKey(e.pointer)) return;
        _points[e.pointer] = e.position;
        if (_points.length == 2 && _startDistance > 0) {
          _fire(_distance / _startDistance);
        }
      },
      onPointerUp: (e) => _points.remove(e.pointer),
      onPointerCancel: (e) => _points.remove(e.pointer),
      onPointerPanZoomStart: (_) => _fired = false,
      onPointerPanZoomUpdate: (e) => _fire(e.scale),
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent) return;
        final ctrl = HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed;
        if (!ctrl) return;
        if (e.timeStamp - _lastFire < const Duration(milliseconds: 500)) return;
        _wheel += e.scrollDelta.dy;
        if (_wheel.abs() < 30) return;
        // Scrolling down / away zooms out, like a browser.
        _wheel > 0 ? widget.onZoomOut() : widget.onZoomIn();
        _wheel = 0;
        _lastFire = e.timeStamp;
      },
      child: widget.child,
    );
  }
}
