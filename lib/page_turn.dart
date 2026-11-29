part of 'week_spread.dart';

/// The pages of the spread being left behind while a turn is in progress.
class _Turn {
  const _Turn(this.dir, this.oldLeft, this.oldRight);

  /// +1 turns forward (right leaf lifts and lands on the left), -1 backward.
  final int dir;
  final Widget oldLeft, oldRight;
}

const _spineWidth = 24.0;
const _halfSpine = _spineWidth / 2;

/// An open book whose leaf curls over the spine like real paper.
///
/// The turning leaf is photographed (front and back) and redrawn every frame
/// as a mesh wrapped around a moving cylinder, so it bends instead of
/// swinging stiffly. Backward turns are the mirror image of forward ones.
class _TurningBook extends StatefulWidget {
  const _TurningBook({
    required this.animation,
    required this.turn,
    required this.newLeft,
    required this.newRight,
    required this.onReady,
  });

  final Animation<double> animation;
  final _Turn turn;
  final Widget newLeft, newRight;

  /// Called once the leaf has been photographed and the animation can run.
  final VoidCallback onReady;

  @override
  State<_TurningBook> createState() => _TurningBookState();
}

class _TurningBookState extends State<_TurningBook> {
  final _frontKey = GlobalKey();
  final _backKey = GlobalKey();
  ui.Image? _front, _back;
  bool _captured = false;
  bool _disposed = false;

  bool get _forward => widget.turn.dir > 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _capture());
  }

  static const _shootLimit = Duration(seconds: 2);

  Future<ui.Image?> _shoot(GlobalKey key, double ratio) async {
    final boundary =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    return boundary?.toImage(pixelRatio: ratio);
  }

  Future<void> _capture() async {
    if (_disposed || !mounted) return;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    try {
      // On the web a photo can hang for good once the browser is short of
      // graphics memory; without a limit the turn would never start (nor
      // end) and no further page could be turned.
      final front = await _shoot(_frontKey, ratio).timeout(_shootLimit);
      final back = await _shoot(_backKey, ratio).timeout(_shootLimit);
      if (_disposed) {
        front?.dispose();
        back?.dispose();
        return;
      }
      _front = front;
      _back = back;
    } catch (e) {
      debugPrint('Page turn capture failed: $e');
    }
    if (!mounted) return;
    setState(() => _captured = true);
    widget.onReady();
  }

  @override
  void dispose() {
    _disposed = true;
    _front?.dispose();
    _back?.dispose();
    super.dispose();
  }

  static Widget _spineHalf({required bool leftSide}) => SizedBox(
        width: _halfSpine,
        child: ClipRect(
          child: OverflowBox(
            alignment: leftSide ? Alignment.centerLeft : Alignment.centerRight,
            minWidth: _spineWidth,
            maxWidth: _spineWidth,
            child: const _Spine(),
          ),
        ),
      );

  static Widget _leftHalf(Widget page) => ColoredBox(
        color: _paperColor,
        child: Row(children: [
          Expanded(child: page),
          _spineHalf(leftSide: true),
        ]),
      );

  static Widget _rightHalf(Widget page) => ColoredBox(
        color: _paperColor,
        child: Row(children: [
          _spineHalf(leftSide: false),
          Expanded(child: page),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final t = widget.turn;
    final Widget left, right;
    if (!_captured) {
      // Photo stage: looks like the book as it was, with the new page that
      // will appear on the back of the leaf hidden underneath.
      if (_forward) {
        left = Stack(fit: StackFit.expand, children: [
          RepaintBoundary(key: _backKey, child: _leftHalf(widget.newLeft)),
          _leftHalf(t.oldLeft),
        ]);
        right = RepaintBoundary(key: _frontKey, child: _rightHalf(t.oldRight));
      } else {
        left = RepaintBoundary(key: _frontKey, child: _leftHalf(t.oldLeft));
        right = Stack(fit: StackFit.expand, children: [
          RepaintBoundary(key: _backKey, child: _rightHalf(widget.newRight)),
          _rightHalf(t.oldRight),
        ]);
      }
    } else {
      left = _leftHalf(_forward ? t.oldLeft : widget.newLeft);
      right = _rightHalf(_forward ? widget.newRight : t.oldRight);
    }

    return _BookFrame(
      clip: false,
      child: LayoutBuilder(builder: (context, box) {
        final half = box.maxWidth / 2;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // The pages and the leaf each in a layer of their own: the leaf
            // is drawn anew every frame, and without these the pages under
            // it (text, rules, ink, photos) would be drawn again with it.
            Positioned.fill(
              child: RepaintBoundary(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Stack(children: [
                    Positioned(left: 0, width: half, top: 0, bottom: 0, child: left),
                    Positioned(left: half, width: half, top: 0, bottom: 0, child: right),
                  ]),
                ),
              ),
            ),
            if (_captured && _front != null && _back != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _CurlPainter(
                        animation: widget.animation,
                        front: _front!,
                        back: _back!,
                        forward: _forward,
                        ratio: MediaQuery.devicePixelRatioOf(context),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      }),
    );
  }
}

/// Draws a page half (width W, from the spine outwards) wrapped around a
/// vertical cylinder that sweeps from the outer edge to the spine.
class _CurlPainter extends CustomPainter {
  _CurlPainter({
    required this.animation,
    required this.front,
    required this.back,
    required this.forward,
    required this.ratio,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final ui.Image front, back;
  final bool forward;
  final double ratio;

  static const _strips = 64;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 2; // page half width
    final h = size.height;
    final t = Curves.easeInOut.transform(animation.value.clamp(0.0, 1.0));
    if (t <= 0) {
      _flat(canvas, w, h); // not started: the leaf lies flat
      return;
    }

    final lift = math.sin(math.pi * t);
    final f = w * (1 - t); // where the paper starts to bend
    final r = math.max(w * 0.2 * math.pow(lift, 0.6), 0.5); // roll radius
    final d = w * 3.2; // viewing distance for perspective
    final split = math.min(w, f + math.pi / 2 * r); // front/back boundary

    canvas.save();
    canvas.translate(size.width / 2, 0);
    if (!forward) canvas.scale(-1, 1);

    // Shadow cast on the page being uncovered.
    final castW = r * 2.2 + w * 0.05;
    canvas.drawRect(
      Rect.fromLTRB(f, 0, math.min(w, f + castW), h),
      Paint()
        ..shader = ui.Gradient.linear(Offset(f, 0), Offset(f + castW, 0), [
          Colors.black.withValues(alpha: 0.16 * lift),
          Colors.transparent,
        ]),
    );

    _mesh(canvas, front, 0, split, h, w, f, r, d, isFront: true);
    if (split < w) {
      _mesh(canvas, back, split, w, h, w, f, r, d, isFront: false);
    }
    canvas.restore();
  }

  void _flat(Canvas canvas, double w, double h) {
    canvas.save();
    canvas.translate(w, 0);
    if (!forward) canvas.scale(-1, 1);
    _mesh(canvas, front, 0, w, h, w, w, 0.5, w * 3.2, isFront: true);
    canvas.restore();
  }

  /// Position (x along the page plane, z towards the viewer) and the angle
  /// the paper has turned through, for distance [u] from the spine.
  (double, double, double) _bend(double u, double f, double r) {
    if (u <= f) return (u, 0, 0);
    final s = u - f;
    final theta = s / r;
    if (theta <= math.pi) {
      return (f + r * math.sin(theta), r * (1 - math.cos(theta)), theta);
    }
    return (f - (s - math.pi * r), 2 * r, theta);
  }

  void _mesh(Canvas canvas, ui.Image image, double u0, double u1, double h,
      double w, double f, double r, double d,
      {required bool isFront}) {
    const n = _strips;
    final pos = Float32List((n + 1) * 4);
    final tex = Float32List((n + 1) * 4);
    final col = Int32List((n + 1) * 2);
    for (var i = 0; i <= n; i++) {
      final u = u0 + (u1 - u0) * i / n;
      final (x, z, theta) = _bend(u, f, r);
      final sc = d / (d - z);
      pos[i * 4] = x * sc;
      pos[i * 4 + 1] = h / 2 - h / 2 * sc;
      pos[i * 4 + 2] = x * sc;
      pos[i * 4 + 3] = h / 2 + h / 2 * sc;
      // The front image has the spine on its left edge for forward turns;
      // the back image has it on its right edge (and vice versa).
      final fromSpine = isFront == forward;
      final tx = fromSpine ? u : w - u;
      tex[i * 4] = tx * ratio;
      tex[i * 4 + 1] = 0;
      tex[i * 4 + 2] = tx * ratio;
      tex[i * 4 + 3] = h * ratio;

      double b;
      if (isFront) {
        b = 1 - 0.28 * math.sin(math.min(theta, math.pi / 2));
      } else {
        final c = -math.cos(math.min(theta, math.pi));
        b = 0.80 + 0.17 * c.clamp(0.0, 1.0);
      }
      final v = (b * 255).round().clamp(0, 255);
      final argb = 0xFF000000 | (v << 16) | (v << 8) | v;
      col[i * 2] = argb;
      col[i * 2 + 1] = argb;
    }
    final vertices = ui.Vertices.raw(ui.VertexMode.triangleStrip, pos,
        textureCoordinates: tex, colors: col);
    final paint = Paint()
      ..shader = ui.ImageShader(
          image, TileMode.clamp, TileMode.clamp, Matrix4.identity().storage)
      ..isAntiAlias = true;
    canvas.drawVertices(vertices, BlendMode.modulate, paint);
    vertices.dispose();
  }

  @override
  bool shouldRepaint(_CurlPainter old) =>
      old.front != front || old.back != back || old.forward != forward;
}
