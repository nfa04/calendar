import 'dart:typed_data';

import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as im;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoCalendar implements CalendarProvider {
  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;
  @override
  Future<List<CalendarInfo>> listCalendars() async => [
    const CalendarInfo(id: 'c', name: 'Cal', readOnly: false),
  ];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      [];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

String _key(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  testWidgets('phone: a photo on a day can be resized, and a pinch on it '
      'does not leave the week', (tester) async {
    CalendarService.instance = CalendarService(_NoCalendar());
    SharedPreferences.setMockInitialValues({});
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      // The test font is much wider than real ones.
      if (d.toString().contains('overflowed')) return;
      orig?.call(d);
    };
    addTearDown(() => FlutterError.onError = orig);
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
    final day = _key(monday);
    final book = PhotoBook.instance;
    late CalendarApp app;
    late String id;
    await tester.runAsync(() async {
      final store = await PlannerStore.open(path: inMemoryDatabasePath);
      final notes = Notes(store, await store.loadNotes());
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store);
      await book.attach(store);
      final img = im.Image(width: 300, height: 200);
      await book.add(day, Uint8List.fromList(im.encodeJpg(img)), 1.5);
      id = book.on(day).single.id;
      app = CalendarApp(store: store, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(1080, 2340);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    // The day has grown to hold its photo: tapping it shows the handle, and
    // the handle is inside the page where a finger can reach it.
    await tester.tap(find.byType(SectionPhotos).first, warnIfMissed: false);
    book.select(id);
    await tester.pumpAndSettle();
    final handle = find.byIcon(Icons.open_in_full);
    expect(handle, findsOneWidget);
    expect(tester.hitTestOnBinding(tester.getCenter(handle)).path.any(
        (e) => e.target == tester.renderObject(handle)), isTrue);

    final before = book[id]!.width;
    await tester.drag(handle, const Offset(50, 35));
    await tester.pumpAndSettle();
    expect(book[id]!.width, greaterThan(before));

    // A pinch on the photo makes it smaller and stays in the week.
    final bigger = book[id]!.width;
    final centre = tester.getCenter(find.descendant(
        of: find.byType(SectionPhotos).first, matching: find.byType(Image)));
    final a = await tester.startGesture(centre - const Offset(30, 0));
    final b = await tester.startGesture(centre + const Offset(30, 0));
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(centre - Offset(30 - i * 2.5, 0));
      await b.moveTo(centre + Offset(30 - i * 2.5, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(find.byType(SectionPhotos), findsWidgets, reason: 'still the week');
    expect(book[id]!.width, lessThan(bigger));

    // Typing in the day: focus mode makes it taller, but the photo stays
    // where it was on the day.
    final image = find.descendant(
        of: find.byType(SectionPhotos).first, matching: find.byType(Image));
    final photos = find.byType(SectionPhotos).first;
    final onDay = tester.getRect(image).top - tester.getRect(photos).top;
    await tester.tap(find.byType(TextField).at(1), warnIfMissed: false);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 380 * 2.625);
    // The days glide into place rather than jumping: half way through, the
    // page is between the two layouts.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midway = tester.getRect(find.byType(TextField).at(1)).height;
    await tester.pumpAndSettle();
    final typing = tester.getRect(find.byType(TextField).at(1)).height;
    expect(midway, lessThan(typing - 1));
    expect(tester.getRect(image).top - tester.getRect(photos).top,
        closeTo(onDay, 1));

    // And it can still be dragged about, without the page scrolling instead.
    book.select(id);
    await tester.pumpAndSettle();
    final y = book[id]!.y;
    final at = tester.getRect(image).top;
    await tester.drag(image, const Offset(0, 15));
    await tester.pumpAndSettle();
    expect(book[id]!.y, greaterThan(y));
    expect(tester.getRect(image).top, closeTo(at + 15, 2));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  });
}
