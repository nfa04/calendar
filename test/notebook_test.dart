import 'dart:convert';
import 'dart:io';

import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:image/image.dart' as im;
import 'package:shared_preferences/shared_preferences.dart';

Future<PlannerStore> _store() async {
  final dir = Directory.systemTemp.createTempSync('notebook_test');
  addTearDown(() => deleteTempDir(dir));
  return PlannerStore.open(path: '${dir.path}/planner.db');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('big photos are shrunk to a JPEG that fits a calendar entry', () {
    final big = im.Image(width: 3000, height: 2000);
    im.fill(big, color: im.ColorRgb8(200, 120, 90));
    final (jpeg, aspect) = shrink(Uint8List.fromList(im.encodePng(big)))!;
    final out = im.decodeJpg(jpeg)!;
    expect(out.width, PhotoBook.maxEdge);
    expect(aspect, closeTo(1.5, 0.01));
    expect(jpeg.length, lessThan(300 * 1024));
    expect(shrink(Uint8List.fromList([1, 2, 3])), isNull);
  });

  testWidgets('the browser path shrinks a photo with the image decoder',
      (tester) async {
    final big = im.Image(width: 1500, height: 3000);
    im.fill(big, color: im.ColorRgb8(200, 120, 90));
    final small = await tester.runAsync(
        () => shrinkInBrowser(Uint8List.fromList(im.encodePng(big))));
    final out = im.decodeJpg(small!.$1)!;
    expect(out.height, PhotoBook.maxEdge);
    expect(out.width, PhotoBook.maxEdge ~/ 2);
    expect(small.$2, closeTo(0.5, 0.01));
  });

  testWidgets('on a Mac, a picture Dart cannot read is converted by macOS',
      (tester) async {
    final jpeg = im.encodeJpg(im.Image(width: 300, height: 200));
    Object? asked;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('org.nfa04.calendar/picture'), (call) async {
      asked = call.arguments;
      return jpeg;
    });
    final heic = Uint8List.fromList([0, 0, 0, 24, 102, 116, 121, 112]);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final small = await tester.runAsync(() => shrinkOnMac(heic));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final none = await tester.runAsync(() => shrinkOnMac(heic));
    debugDefaultTargetPlatformOverride = null;
    expect((asked as Map)['maxEdge'], PhotoBook.maxEdge);
    expect(small!.$2, closeTo(1.5, 0.01));
    expect(none, isNull);
  });

  test('photos are stored, moved, synced in and removed', () async {
    final store = await _store();
    final book = PhotoBook.instance;
    await book.attach(store);
    await book.add('2026-11-21', Uint8List.fromList([1, 2, 3]), 1.5);
    final p = book.on('2026-11-21').single;
    expect(book.on('2026-11-22'), isEmpty);

    book.adjust(p.id, (c) => c.copyWith(x: 0.2));
    await book.commit(p.id);
    expect((await store.loadPhotoMeta())[p.id], contains('"x":0.2'));

    // A restart sees it again, with its picture.
    await book.attach(store);
    expect(book[p.id]!.x, 0.2);
    expect(await store.loadPhotoData(p.id), [1, 2, 3]);

    // Another device moved it.
    await book.applyMeta(p.id, Uint8List.fromList(utf8.encode(p.copyWith(x: 0.9).toJson())));
    expect(book[p.id]!.x, 0.9);

    await book.remove(p.id);
    expect(book.on('2026-11-21'), isEmpty);
    expect(await store.loadPhotoData(p.id), isNull);
  });

  test('notes pages keep their order and take remote changes', () async {
    final store = await _store();
    final notes = Notes(store, {});
    final book = NotesBook.instance;
    await book.attach(store);
    final a = await book.add(Paper.lined);
    final b = await book.add(Paper.grid);
    expect(book.pages.map((p) => p.id), [a.id, b.id]);

    await book.setPaper(a.id, Paper.dotted);
    await book.attach(store);
    expect(book.pages.first.paper, Paper.dotted);

    await book.applyRemote('zz', Uint8List.fromList(utf8.encode('{"p":"blank","c":1}')));
    expect(book.pages.first.id, 'zz'); // oldest first

    notes['page-${b.id}'] = 'text';
    await book.remove(b, notes);
    expect(book.pages.map((p) => p.id), isNot(contains(b.id)));
    expect(notes['page-${b.id}'], '');
  });
}
