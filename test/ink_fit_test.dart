// Handwriting from a large screen on a small one: all of it shows, what is
// added there lands in the right place, and nothing saved is changed.
import 'dart:io';

import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/unsupported_calendar_provider.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pen_ink/pen_ink.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_dir.dart';

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  final key = monday.toIso8601String().substring(0, 10);

  /// The writing area showing [strokes], and its place on the screen.
  Finder canvasOf(List<InkStroke> strokes) => find.byWidgetPredicate((w) =>
      w is InkCanvas && strokes.isNotEmpty && w.strokes.contains(strokes.first));

  Future<void> open(WidgetTester tester, Size size, List<InkStroke> ink) async {
    CalendarService.instance = CalendarService(const UnsupportedCalendarProvider());
    SharedPreferences.setMockInitialValues({});
    late CalendarApp app;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('ink_fit');
      addTearDown(() => deleteTempDir(dir));
      final store = await PlannerStore.open(path: '${dir.path}/p.db');
      await InkSettings.instance.load();
      await InkBook.instance.attach(store);
      await PhotoBook.instance.attach(store);
      await NotesBook.instance.attach(store);
      await InkBook.instance.applyRemote(key, InkCodec.encode(ink));
      app = CalendarApp(store: store, notes: Notes(store, {}), dayColors: const {});
    });
    addTearDown(() => InkBook.instance.applyRemote(key, null));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
  }

  InkStroke at(double x, double y) =>
      InkStroke(points: [Offset(x, y), Offset(x + 40, y + 10)]);

  for (final (name, size) in [
    ('phone', const Size(400, 850)),
    ('small window', const Size(700, 500)),
  ]) {
    testWidgets('$name: all of a tablet\'s writing is on the page', (tester) async {
      final ink = [at(20, 60), at(700, 60), at(300, 200)];
      final saved = InkCodec.encode(ink);
      await open(tester, size, ink);
      final shown = InkBook.instance.strokesOf(key);
      final f = canvasOf(shown);
      final canvas = tester.widget<InkCanvas>(f), box = tester.renderObject<RenderBox>(f);
      final area = tester.getRect(f);
      expect(canvas.zoom, lessThan(1));
      for (final s in shown) {
        for (final p in s.points) {
          expect(area.inflate(0.01).contains(box.localToGlobal(p)), isTrue, reason: '$p');
        }
      }
      expect(area.right, lessThanOrEqualTo(size.width));
      expect(InkBook.instance.encoded(key), saved, reason: 'nothing is rewritten');

      // Writing on it: under the finger, in the coordinates of the rest.
      InkSettings.instance.togglePen();
      addTearDown(() {
        if (InkSettings.instance.penOn) InkSettings.instance.togglePen();
      });
      await tester.pumpAndSettle();
      // (The toolbar has come up and moved the page.)
      final writing = tester.widget<InkCanvas>(f);
      final from = tester.getRect(f).topLeft + const Offset(100, 30);
      final g = await tester.startGesture(from);
      await g.moveBy(const Offset(20, 0));
      await g.up();
      await tester.pump();
      final added = InkBook.instance.strokesOf(key).last;
      expect(InkBook.instance.strokesOf(key), hasLength(4));
      expect((box.localToGlobal(added.points.first) - from).distance, lessThan(0.1));
      expect(added.width * writing.zoom, closeTo(InkSettings.instance.width, 0.01));

      // Rubbing out the outermost stroke leaves the others where they are.
      InkBook.instance.erase(key, [shown[1]]);
      await tester.pump();
      expect(tester.widget<InkCanvas>(canvasOf(shown)).zoom, writing.zoom);
      await tester.runAsync(InkBook.instance.flush);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('writing that fits is shown as it was drawn', (tester) async {
    await open(tester, const Size(400, 850), [at(20, 40), at(330, 40)]);
    expect(tester.widget<InkCanvas>(canvasOf(InkBook.instance.strokesOf(key))).zoom, 1);
  });
}
