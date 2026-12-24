import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// The kinds of pen a stroke can be drawn with.
enum InkTool {
  /// A ballpoint: thicker where the pen presses harder.
  pen,

  /// Graphite: grainy edges, a little see-through, follows the pressure.
  pencil,

  /// Smooth, very pressure-sensitive, running out to a point at both ends.
  fountain,

  /// An even, thick felt line.
  marker,

  /// A wide see-through band, drawn beneath all other ink.
  highlighter;

  /// How opaque the line is; overlaps within one stroke do not darken.
  double get opacity => switch (this) {
        pencil => 0.8,
        marker => 0.88,
        highlighter => 0.35,
        _ => 1,
      };

  bool get usesPressure => this == pen || this == pencil || this == fountain;

  /// Drawn before (under) the other strokes.
  bool get under => this == highlighter;
}

/// One pen stroke. Points are in the logical pixels of the surface it was
/// drawn on. Its smoothed outline is built once, on first use.
class InkStroke {
  InkStroke({
    required List<Offset> points,
    List<double>? pressures,
    this.color = 0,
    this.width = 2,
    this.tool = InkTool.pen,
  })  : points = List.unmodifiable(points),
        pressures = pressures == null ? null : List.unmodifiable(pressures);

  final List<Offset> points;

  /// 0..1 for every point, or null for a pen that cannot tell (finger, mouse).
  final List<double>? pressures;

  /// Meaning is up to the app (an index into its palette, say).
  final int color;

  /// Nominal line width in logical pixels.
  final double width;

  final InkTool tool;

  /// The furthest right and down the pen went.
  late final Offset _reach = _boundsOf(points).bottomRight;

  Path? _ribbon;
  Rect? _bounds;
  List<Offset>? _smooth;
  List<double>? _smoothHalf;

  /// The filled shape of the stroke, thicker where the pen pressed harder.
  /// Round caps are [caps].
  Path get ribbon => _ribbon ??= _build();

  /// The smoothed centre line and the half-width of the stroke at each of
  /// its points, for drawing the stroke somewhere other than a [Canvas]
  /// (a PDF, say). Pencil's grainy edges are not part of it.
  (List<Offset>, List<double>) get skeleton {
    ribbon;
    return (_smooth!, _smoothHalf!);
  }

  /// Circle centres and radii that round off the two ends.
  List<(Offset, double)> get caps {
    ribbon;
    final p = _smooth!, h = _smoothHalf!;
    return [(p.first, h.first), if (p.length > 1) (p.last, h.last)];
  }

  /// The same stroke, moved by [d].
  InkStroke translated(Offset d) => InkStroke(
      points: [for (final p in points) p + d],
      pressures: pressures,
      color: color,
      width: width,
      tool: tool);

  /// The stroke without what runs past the right or bottom edge of a surface
  /// of [size] (either may be infinite). A pen that lands on the surface may
  /// slide off it; what it draws there is never seen, and must not make the
  /// stroke seem to come from a larger surface (see [inkZoom]).
  InkStroke trimmedTo(Size size) {
    bool inside(Offset p) => p.dx <= size.width && p.dy <= size.height;
    if (!inside(points.first) || points.every(inside)) return this;
    final pts = <Offset>[], pr = <double>[];
    void add(Offset p, double? pressure) {
      pts.add(p);
      if (pressure != null) pr.add(pressure);
    }

    add(points.first, pressures?.first);
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      if (inside(a) != inside(b)) {
        // Where the line crosses the edge, from its end inside.
        final (from, to) = inside(a) ? (a, b) : (b, a);
        var t = 1.0;
        if (to.dx > size.width) t = math.min(t, (size.width - from.dx) / (to.dx - from.dx));
        if (to.dy > size.height) t = math.min(t, (size.height - from.dy) / (to.dy - from.dy));
        final p = Offset.lerp(from, to, t)!;
        add(Offset(math.min(p.dx, size.width), math.min(p.dy, size.height)), pressures?[i]);
      }
      if (inside(b)) add(b, pressures?[i]);
    }
    return InkStroke(
        points: pts,
        pressures: pressures == null ? null : pr,
        color: color,
        width: width,
        tool: tool);
  }

  /// Whether at least half of the stroke's length lies inside [lasso].
  /// Measured along the line rather than by counting points, since a mouse
  /// records few points for a long stroke and a pen very many.
  bool mostlyInside(List<Offset> lasso) {
    if (lasso.length < 3 || points.isEmpty) return false;
    final box = _boundsOf(lasso);
    if (!box.overlaps(_boundsOf(points).inflate(0.1))) return false;
    var inside = 0, total = 0;
    void count(Offset p) {
      total++;
      if (box.contains(p) && _inPolygon(p, lasso)) inside++;
    }

    count(points.first);
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final steps = ((b - a).distance / 3).ceil();
      for (var k = 1; k <= steps; k++) {
        count(Offset.lerp(a, b, k / steps)!);
      }
    }
    return inside * 2 >= total;
  }

  static bool _inPolygon(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  Rect get bounds =>
      _bounds ??= _boundsOf(points).inflate(width * 1.2);

  static Rect _boundsOf(List<Offset> pts) {
    var l = pts.first.dx, r = l, t = pts.first.dy, b = t;
    for (final p in pts) {
      l = math.min(l, p.dx);
      r = math.max(r, p.dx);
      t = math.min(t, p.dy);
      b = math.max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Whether [at] lies within [reach] of the line.
  bool touches(Offset at, double reach) {
    if (!bounds.inflate(reach).contains(at)) return false;
    final r2 = (reach + width / 2) * (reach + width / 2);
    for (var i = 0; i < points.length; i++) {
      final a = points[i];
      if (i == 0) {
        if ((a - at).distanceSquared <= r2) return true;
        continue;
      }
      if (_segDist2(points[i - 1], a, at) <= r2) return true;
    }
    return false;
  }

  static double _segDist2(Offset a, Offset b, Offset p) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distanceSquared;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distanceSquared;
  }

  Path _build() {
    var pts = points;
    var pr = pressures;
    // Two rounds of Chaikin corner cutting turn the pen's sample points into
    // a smooth curve, even when the device reports few of them (a fast
    // stroke, a low sample rate).
    for (var round = 0; round < 2 && pts.length > 2; round++) {
      final o = <Offset>[pts.first];
      final q = pr == null ? null : <double>[pr.first];
      for (var i = 0; i < pts.length - 1; i++) {
        final a = pts[i], b = pts[i + 1];
        o
          ..add(Offset.lerp(a, b, 0.25)!)
          ..add(Offset.lerp(a, b, 0.75)!);
        if (q != null) {
          q
            ..add(pr![i] + (pr[i + 1] - pr[i]) * 0.25)
            ..add(pr[i] + (pr[i + 1] - pr[i]) * 0.75);
        }
      }
      o.add(pts.last);
      q?.add(pr!.last);
      pts = o;
      pr = q;
    }
    final n = pts.length;
    final half = [
      for (var i = 0; i < n; i++)
        width / 2 * _factor(pr?[i]),
    ];
    if (tool == InkTool.fountain && n > 2) {
      // Run out to a point over the first and last stretch of the line.
      final along = <double>[0];
      for (var i = 1; i < n; i++) {
        along.add(along.last + (pts[i] - pts[i - 1]).distance);
      }
      final total = along.last;
      final reach = math.min(total * 0.3, width * 7);
      if (reach > 0) {
        for (var i = 0; i < n; i++) {
          final t = math.min(along[i], total - along[i]) / reach;
          half[i] *= 0.2 + 0.8 * math.sqrt(t.clamp(0.0, 1.0));
        }
      }
    }
    _smooth = pts;
    _smoothHalf = half;
    final path = Path();
    if (n < 2) return path;

    final left = <Offset>[], right = <Offset>[];
    for (var i = 0; i < n; i++) {
      final a = pts[math.max(0, i - 1)], b = pts[math.min(n - 1, i + 1)];
      var d = b - a;
      if (d == Offset.zero) d = const Offset(1, 0);
      final nrm = Offset(-d.dy, d.dx) / d.distance;
      if (tool == InkTool.pencil) {
        // Uneven, grainy edges, the same every time the stroke is drawn.
        left.add(pts[i] + nrm * half[i] * (1 + 0.22 * _noise(i, 1)));
        right.add(pts[i] - nrm * half[i] * (1 + 0.22 * _noise(i, 2)));
      } else {
        left.add(pts[i] + nrm * half[i]);
        right.add(pts[i] - nrm * half[i]);
      }
    }
    path.moveTo(left.first.dx, left.first.dy);
    for (final p in left.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    for (final p in right.reversed) {
      path.lineTo(p.dx, p.dy);
    }
    path.close();
    return path;
  }

  /// How thick the line is at a point pressed with [p] (null: unknown),
  /// relative to [width].
  double _factor(double? p) => switch (tool) {
        InkTool.marker || InkTool.highlighter => 1,
        InkTool.pencil => p == null ? 0.9 : 0.5 + 0.8 * p,
        InkTool.fountain => p == null ? 1 : 0.25 + 1.5 * p,
        InkTool.pen => p == null ? 1 : 0.45 + 1.1 * p,
      };

  /// A repeatable pseudo-random number in -1..1.
  double _noise(int i, int salt) {
    final v = math.sin(i * 12.9898 + salt * 78.233 + points.length * 3.7) *
        43758.5453;
    return (v - v.floorToDouble()) * 2 - 1;
  }

  /// Paints the stroke in [paint] (its colour already set).
  void paintOn(Canvas canvas, Paint paint) {
    final see = tool.opacity < 1;
    if (see) {
      // Paint opaque into a layer and fade it as a whole, so the end caps
      // and places where the line crosses itself do not show darker.
      canvas.saveLayer(bounds,
          Paint()..color = Color.fromRGBO(0, 0, 0, tool.opacity));
    }
    if (points.length == 1) {
      canvas.drawCircle(points.first,
          width / 2 * _factor(pressures?.first), paint);
    } else {
      canvas.drawPath(ribbon, paint);
      for (final (c, r) in caps) {
        canvas.drawCircle(c, r, paint);
      }
    }
    if (see) canvas.restore();
  }
}

/// How much to shrink [strokes] (all together, towards the top left) so that
/// ink drawn on a larger surface shows whole on one of [size]; 1 when it fits.
/// The height may be infinite, for a surface that grows with its ink.
///
/// Strokes don't say how large their surface was. But a pen always lands on
/// it, so a stroke that starts beyond the edge came from a larger one. One
/// that only runs a little past the edge may just be a pen that slid off
/// here, and is cut off as it was when drawn.
double inkZoom(Iterable<InkStroke> strokes, Size size) {
  if (size.isEmpty) return 1;
  var right = 0.0, bottom = 0.0, startX = 0.0, startY = 0.0;
  for (final s in strokes) {
    final r = s._reach;
    right = math.max(right, r.dx);
    bottom = math.max(bottom, r.dy);
    startX = math.max(startX, s.points.first.dx);
    startY = math.max(startY, s.points.first.dy);
  }
  double fit(double have, double start, double end, double slip) =>
      start > have + 0.5 || end > have * slip ? have / end : 1;
  // Writing runs into the next day's lines far more easily than off the side.
  return math.min(fit(size.width, startX, right, 1.08),
      size.height.isFinite ? fit(size.height, startY, bottom, 1.25) : 1);
}

/// Compact binary form for a list of strokes: float32 points, one byte of
/// pressure per point. Version 2 adds a byte for the tool, version 3 widens the colour to 32 bits (a palette index, or an opaque ARGB value for custom colours); version 1 data
/// (all pen) still reads.
abstract final class InkCodec {
  static const _version = 3;

  static Uint8List encode(List<InkStroke> strokes) {
    var size = 1 + 4;
    for (final s in strokes) {
      size += 4 + 1 + 4 + 4 + 1 + s.points.length * 8 +
          (s.pressures == null ? 0 : s.points.length);
    }
    final bd = ByteData(size);
    var o = 0;
    bd.setUint8(o++, _version);
    bd.setUint32(o, strokes.length);
    o += 4;
    for (final s in strokes) {
      bd.setUint32(o, s.color);
      o += 4;
      bd.setUint8(o++, s.tool.index);
      bd.setFloat32(o, s.width);
      o += 4;
      bd.setUint32(o, s.points.length);
      o += 4;
      bd.setUint8(o++, s.pressures == null ? 0 : 1);
      for (final p in s.points) {
        bd.setFloat32(o, p.dx);
        bd.setFloat32(o + 4, p.dy);
        o += 8;
      }
      if (s.pressures != null) {
        for (final v in s.pressures!) {
          bd.setUint8(o++, (v.clamp(0.0, 1.0) * 255).round());
        }
      }
    }
    return bd.buffer.asUint8List();
  }

  /// Returns what could be read; a damaged tail is dropped, never thrown.
  static List<InkStroke> decode(Uint8List bytes) {
    final out = <InkStroke>[];
    try {
      final bd = ByteData.sublistView(bytes);
      var o = 0;
      final version = bd.getUint8(o++);
      if (version < 1 || version > _version) return out;
      final count = bd.getUint32(o);
      o += 4;
      for (var i = 0; i < count; i++) {
        final int color;
        if (version >= 3) {
          color = bd.getUint32(o);
          o += 4;
        } else {
          color = bd.getUint8(o++);
        }
        var tool = InkTool.pen;
        if (version >= 2) {
          final t = bd.getUint8(o++);
          if (t < InkTool.values.length) tool = InkTool.values[t];
        }
        final width = bd.getFloat32(o);
        o += 4;
        final n = bd.getUint32(o);
        o += 4;
        final hasP = bd.getUint8(o++) == 1;
        if (n == 0) continue;
        final pts = <Offset>[];
        for (var k = 0; k < n; k++) {
          pts.add(Offset(bd.getFloat32(o), bd.getFloat32(o + 4)));
          o += 8;
        }
        List<double>? pr;
        if (hasP) {
          pr = [for (var k = 0; k < n; k++) bd.getUint8(o++) / 255];
        }
        out.add(InkStroke(
            points: pts, pressures: pr, color: color, width: width, tool: tool));
      }
    } catch (_) {}
    return out;
  }
}
