import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:image/image.dart' as im;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a photo is selected by a tap and resized by its corner handle',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final book = PhotoBook.instance;
    late String id;
    late PlannerStore store;
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('photo_resize');
      addTearDown(() => deleteTempDir(dir));
      store = await PlannerStore.open(path: '${dir.path}/p.db');
      await book.attach(store);
      final img = im.Image(width: 300, height: 200);
      await book.add('d', Uint8List.fromList(im.encodeJpg(img)), 1.5);
      id = book.on('d').single.id;
    });
    book.adjust(id, (c) => c.copyWith(x: 0.4, y: 0.4, width: 0.3, rotation: 0));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 600, height: 400, child: SectionPhotos(section: 'd')),
        ),
      ),
    ));
    await tester.pump();

    // No handle until it is tapped.
    expect(find.byIcon(Icons.open_in_full), findsNothing);
    await tester.tapAt(tester.getCenter(find.byType(SectionPhotos)) + const Offset(-60, -40));
    await tester.pump();
    expect(book.selected, id);
    expect(find.byIcon(Icons.open_in_full), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);

    // Pulling the handle away from the middle makes it bigger.
    final before = book[id]!.width;
    await tester.drag(find.byIcon(Icons.open_in_full), const Offset(60, 40));
    await tester.pump();
    expect(book[id]!.width, greaterThan(before));
    final bigger = book[id]!.width;

    // And pushing it back in makes it smaller again.
    await tester.drag(find.byIcon(Icons.open_in_full), const Offset(-80, -50));
    await tester.pump();
    expect(book[id]!.width, lessThan(bigger));

    // "Done" hides the handles.
    await tester.tap(find.byIcon(Icons.check));
    await tester.pump();
    expect(book.selected, isNull);
    expect(find.byIcon(Icons.open_in_full), findsNothing);

    // Each resize is written in the background; the test ends only once the
    // last one is on disk (much slower on the Windows CI runner).
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        if ((await store.loadPhotoMeta())[id] == book[id]!.toJson()) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
  });

  testWidgets('the handle works where the photo sticks out of its day',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final book = PhotoBook.instance;
    late String id;
    late PlannerStore store;
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('photo_edge');
      addTearDown(() => deleteTempDir(dir));
      store = await PlannerStore.open(path: '${dir.path}/p.db');
      await book.attach(store);
      final img = im.Image(width: 300, height: 200);
      await book.add('edge', Uint8List.fromList(im.encodeJpg(img)), 1.5);
      id = book.on('edge').single.id;
    });
    // Near the day's bottom-right corner: its own corner is past the edge.
    book.adjust(id, (c) => c.copyWith(x: 0.95, y: 0.9, width: 0.3, rotation: 0));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 600, height: 400, child: SectionPhotos(section: 'edge')),
        ),
      ),
    ));
    await tester.pump();

    final day = tester.getRect(find.byType(SectionPhotos));
    // Tapped where it is inside the day, away from its buttons.
    await tester.tapAt(day.bottomRight - const Offset(50, 30));
    await tester.pump();
    expect(book.selected, id);

    final handle = tester.getCenter(find.byIcon(Icons.open_in_full));
    expect(day.contains(handle), isFalse, reason: 'the case being tested');
    final before = book[id]!.width;
    await tester.dragFrom(handle, const Offset(-40, -25));
    await tester.pump();
    expect(book[id]!.width, lessThan(before));

    await tester.tap(find.byIcon(Icons.check));
    await tester.pump();
    expect(book.selected, isNull);

    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        if ((await store.loadPhotoMeta())[id] == book[id]!.toJson()) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
  });

  testWidgets('with a mouse, the tooltips of the controls show and Done works',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final book = PhotoBook.instance;
    late String id;
    late PlannerStore store;
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('photo_mouse');
      addTearDown(() => deleteTempDir(dir));
      store = await PlannerStore.open(path: '${dir.path}/p.db');
      await book.attach(store);
      final img = im.Image(width: 300, height: 200);
      await book.add('mouse', Uint8List.fromList(im.encodeJpg(img)), 1.5);
      id = book.on('mouse').single.id;
    });
    // Turned a little and as big as it goes, as when it was first seen.
    book.adjust(id, (c) => c.copyWith(x: 0.5, y: 0.5, width: 0.9, rotation: 0.2));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 600, height: 400, child: SectionPhotos(section: 'mouse')),
        ),
      ),
    ));
    book.select(id);
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final (icon, tip) in [
      (Icons.open_in_full, 'Drag to resize'),
      (Icons.check, 'Done'),
    ]) {
      await mouse.moveTo(tester.getCenter(find.byIcon(icon)));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text(tip), findsOneWidget, reason: 'tooltip of $icon');
    }
    final done = tester.getCenter(find.byIcon(Icons.check));
    await mouse.down(done);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(book.selected, isNull);
    expect(find.byIcon(Icons.open_in_full), findsNothing);

    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        if ((await store.loadPhotoMeta())[id] == book[id]!.toJson()) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
  });
}
