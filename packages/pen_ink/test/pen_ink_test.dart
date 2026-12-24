import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pen_ink/pen_ink.dart';

void main() {
  test('custom colours survive the codec', () {
    final s = InkStroke(
        points: const [Offset(1, 2), Offset(3, 4)], color: 0xFF336699);
    expect(InkCodec.decode(InkCodec.encode([s])).single.color, 0xFF336699);
  });

  test('codec round-trips strokes', () {
    final s = [
      InkStroke(
          points: const [Offset(1, 2), Offset(3.5, 4)],
          pressures: const [0.2, 1],
          color: 2,
          width: 1.8),
      InkStroke(points: const [Offset(9, 9)]),
    ];
    final back = InkCodec.decode(InkCodec.encode(s));
    expect(back.length, 2);
    expect(back[0].points, s[0].points);
    expect(back[0].color, 2);
    expect(back[0].pressures![1], closeTo(1, 0.01));
    expect(back[1].pressures, isNull);
  });

  test('damaged data is dropped, not thrown', () {
    final bytes = InkCodec.encode([
      InkStroke(points: const [Offset(1, 1), Offset(2, 2)])
    ]);
    expect(InkCodec.decode(bytes.sublist(0, bytes.length - 3)), isEmpty);
  });

  test('touches finds strokes near a point', () {
    final s = InkStroke(points: const [Offset(0, 0), Offset(100, 0)]);
    expect(s.touches(const Offset(50, 4), 5), isTrue);
    expect(s.touches(const Offset(50, 30), 5), isFalse);
  });

  test('tools round-trip, and old (version 1) data still reads', () {
    final s = [
      InkStroke(points: const [Offset(1, 2), Offset(5, 5)], tool: InkTool.highlighter, width: 12),
    ];
    expect(InkCodec.decode(InkCodec.encode(s)).single.tool, InkTool.highlighter);
    // Version 1: one stroke, colour 3, width 2, two points, no pressure.
    final v1 = ByteData(1 + 4 + 1 + 4 + 4 + 1 + 16)
      ..setUint8(0, 1)
      ..setUint32(1, 1)
      ..setUint8(5, 3)
      ..setFloat32(6, 2)
      ..setUint32(10, 2)
      ..setUint8(14, 0)
      ..setFloat32(15, 1)
      ..setFloat32(19, 2)
      ..setFloat32(23, 3)
      ..setFloat32(27, 4);
    final back = InkCodec.decode(v1.buffer.asUint8List()).single;
    expect(back.tool, InkTool.pen);
    expect(back.color, 3);
    expect(back.points, const [Offset(1, 2), Offset(3, 4)]);
  });

  test('every tool paints', () {
    final rec = PictureRecorder();
    final c = Canvas(rec);
    for (final t in InkTool.values) {
      InkStroke(
              points: const [Offset(0, 0), Offset(10, 5), Offset(30, 8), Offset(50, 0)],
              pressures: const [0.1, 0.5, 0.9, 0.3],
              tool: t)
          .paintOn(c, Paint());
    }
    rec.endRecording();
  });

  test('mostlyInside measures along the line', () {
    final s = InkStroke(points: const [Offset(0, 0), Offset(100, 0)]);
    const box = [Offset(-10, -10), Offset(70, -10), Offset(70, 10), Offset(-10, 10)];
    const small = [Offset(-10, -10), Offset(30, -10), Offset(30, 10), Offset(-10, 10)];
    expect(s.mostlyInside(box), isTrue);
    expect(s.mostlyInside(small), isFalse);
  });

  Widget host(List<InkStroke> strokes, {bool finger = false,
      void Function(InkStroke)? onStroke, void Function(List<InkStroke>)? onErase,
      void Function(List<InkStroke>, List<InkStroke>)? onReplace,
      bool erasing = false, bool lassoing = false, VoidCallback? onTap}) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(children: [
        GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: const SizedBox.expand()),
        InkCanvas(
          strokes: strokes,
          resolveColor: (_) => Colors.black,
          enabled: true,
          erasing: erasing,
          lassoing: lassoing,
          onReplace: onReplace,
          fingerDraws: finger,
          onStroke: onStroke,
          onErase: onErase,
        ),
      ]),
    );
  }

  testWidgets('a stylus draws and does not tap through', (t) async {
    InkStroke? got;
    var taps = 0;
    await t.pumpWidget(host(const [], onStroke: (s) => got = s, onTap: () => taps++));
    final g = await t.startGesture(const Offset(20, 20), kind: PointerDeviceKind.stylus);
    await g.moveTo(const Offset(60, 40));
    await g.moveTo(const Offset(100, 20));
    await g.up();
    expect(got, isNotNull);
    expect(got!.points.length, 3);
    expect(taps, 0);
  });

  testWidgets('a finger passes through unless allowed', (t) async {
    InkStroke? got;
    var taps = 0;
    await t.pumpWidget(host(const [], onStroke: (s) => got = s, onTap: () => taps++));
    await t.tapAt(const Offset(30, 30));
    expect(got, isNull);
    expect(taps, 1);

    await t.pumpWidget(host(const [], finger: true, onStroke: (s) => got = s, onTap: () => taps++));
    final g = await t.startGesture(const Offset(20, 20));
    await g.moveTo(const Offset(80, 20));
    await g.up();
    expect(got, isNotNull);
  });

  testWidgets('the eraser end removes touched strokes', (t) async {
    final line = InkStroke(points: const [Offset(10, 50), Offset(200, 50)]);
    final other = InkStroke(points: const [Offset(10, 300), Offset(200, 300)]);
    List<InkStroke>? hit;
    await t.pumpWidget(host([line, other], onErase: (h) => hit = h));
    final g = await t.startGesture(const Offset(100, 48), kind: PointerDeviceKind.invertedStylus);
    await g.moveTo(const Offset(120, 52));
    await g.up();
    expect(hit, [line]);
  });

  testWidgets('the lasso selects, moves and deletes strokes', (t) async {
    final a = InkStroke(points: const [Offset(50, 50), Offset(90, 60)]);
    final b = InkStroke(points: const [Offset(300, 300), Offset(340, 310)]);
    var strokes = [a, b];
    List<InkStroke>? old, moved, gone;
    Future<void> show() => t.pumpWidget(host(strokes,
        lassoing: true,
        onReplace: (o, m) {
          old = o;
          moved = m;
          strokes = [m.single, b];
        },
        onErase: (g) => gone = g));
    await show();

    // Loop round a only.
    final g = await t.startGesture(const Offset(30, 30), kind: PointerDeviceKind.stylus);
    for (final p in const [Offset(120, 30), Offset(120, 90), Offset(30, 90), Offset(30, 32)]) {
      await g.moveTo(p);
    }
    await g.up();
    await t.pump();

    // Drag it by (100, 40).
    final d = await t.startGesture(const Offset(70, 55), kind: PointerDeviceKind.stylus);
    await d.moveTo(const Offset(120, 75));
    await d.moveTo(const Offset(170, 95));
    await d.up();
    expect(old, [a]);
    expect(moved!.single.points.first, const Offset(150, 90));
    await show();

    // Still selected: the delete button removes it.
    await t.tap(find.bySemanticsLabel('Delete selection'));
    expect(gone, [moved!.single]);
  });

  group('ink from a larger surface', () {
    InkStroke line(List<Offset> p) => InkStroke(points: p);
    const phone = Size(360, 200);

    test('is shrunk to fit, whole', () {
      final wide = [
        line(const [Offset(10, 10), Offset(60, 20)]),
        line(const [Offset(500, 10), Offset(600, 20)]),
      ];
      expect(inkZoom(wide, phone), closeTo(0.6, 1e-9));
      expect(inkZoom(wide, const Size(600, 200)), 1);
      final tall = [line(const [Offset(10, 390), Offset(20, 400)])];
      expect(inkZoom(tall, phone), 0.5);
      expect(inkZoom(tall, const Size(360, double.infinity)), 1);
      // A single long line that starts on the page but clearly leaves it.
      expect(inkZoom([line(const [Offset(5, 5), Offset(720, 5)])], phone), 0.5);
      expect(inkZoom(const [], phone), 1);
      expect(inkZoom(wide, Size.zero), 1);
    });

    test('a pen that slid off the edge shrinks nothing', () {
      expect(inkZoom([line(const [Offset(300, 5), Offset(380, 5)])], phone), 1);
      expect(inkZoom([line(const [Offset(30, 150), Offset(30, 240)])], phone), 1);
    });

    test('what a pen draws past the edge is trimmed', () {
      final s = InkStroke(
          points: const [Offset(300, 10), Offset(400, 10), Offset(400, 30), Offset(300, 30)],
          pressures: const [0.1, 0.2, 0.3, 0.4]);
      final t = s.trimmedTo(const Size(350, double.infinity));
      expect(t.points,
          const [Offset(300, 10), Offset(350, 10), Offset(350, 30), Offset(300, 30)]);
      expect(t.pressures, hasLength(4));
      expect(identical(s.trimmedTo(Size.infinite), s), isTrue);
    });
  });

  testWidgets('a canvas shown smaller draws, trims and erases in its own pixels',
      (tester) async {
    final strokes = <InkStroke>[];
    var erasing = false;
    late StateSetter set;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 200,
        height: 100,
        child: StatefulBuilder(builder: (_, s) {
          set = s;
          return FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: 400,
              height: 200,
              child: InkCanvas(
                strokes: strokes,
                resolveColor: (_) => const Color(0xFF000000),
                enabled: true,
                erasing: erasing,
                fingerDraws: true,
                zoom: 0.5,
                edge: const Size(400, 200),
                onStroke: (x) => s(() => strokes.add(x)),
                onErase: (hit) => s(() => strokes.removeWhere(hit.contains)),
              ),
            ),
          );
        }),
      ),
    )));
    final g = await tester.startGesture(const Offset(150, 50));
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    await tester.pump();
    expect(strokes.single.points.first, const Offset(300, 100));
    expect(strokes.single.points.last, const Offset(400, 100));
    set(() => erasing = true);
    await tester.pump();
    // 8 pixels away on the screen: within the eraser's reach there.
    await tester.tapAt(const Offset(170, 58));
    await tester.pump();
    expect(strokes, isEmpty);
  });
}
