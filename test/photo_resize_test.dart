import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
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
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('photo_resize');
      addTearDown(() => deleteTempDir(dir));
      await book.attach(await PlannerStore.open(path: '${dir.path}/p.db'));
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
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  });
}
