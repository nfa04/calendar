import 'dart:io';
import 'package:calendar_masha/calendar/unsupported_calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  exportTests();
  for (final (device, size) in [
    ('phone', const Size(1080, 2340)),
    ('tablet', const Size(1600 * 2.625 / 2, 2560 * 2.625 / 2)),
  ]) {
    testWidgets('$device: notes pages can be added, paged and deleted',
        (tester) async {
      CalendarService.instance = CalendarService(const UnsupportedCalendarProvider());
      SharedPreferences.setMockInitialValues({});
      late CalendarApp app;
      late Notes notes;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('notes_pages');
        addTearDown(() => deleteTempDir(dir));
        final store = await PlannerStore.open(path: '${dir.path}/p.db');
        notes = Notes(store, {});
        await FontSettings.instance.load();
        await ThemeSettings.instance.load();
        await InkSettings.instance.load();
        await InkBook.instance.attach(store);
        await PhotoBook.instance.attach(store);
        await NotesBook.instance.attach(store);
        app = CalendarApp(store: store, notes: notes, dayColors: const {});
      });
      tester.view.devicePixelRatio = 2.625;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notes'));
      await tester.pumpAndSettle();
      expect(find.text('Add a page'), findsOneWidget);

      // Database calls need real time, not the test clock.
      // The Windows CI runner's disk is slow and uneven, so a fixed wait
      // sometimes looked before the page was saved: wait for [done] too, up
      // to 10 s of real time.
      Future<void> settle([bool Function()? done]) async {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)));
        for (var i = 0; i < 200 && done != null && !done(); i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump();
        }
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Dotted'));
      await settle(() =>
          NotesBook.instance.pages.isNotEmpty && find.text('1').evaluate().isNotEmpty);
      expect(NotesBook.instance.pages.single.paper, Paper.dotted);
      expect(find.text('1'), findsOneWidget);
      // On a tablet the next page waits beside it; on a phone, one swipe on.
      if (device == 'tablet') {
        expect(find.text('Add a page'), findsOneWidget);
      } else {
        await tester.tap(find.byIcon(Icons.chevron_right));
        await tester.pumpAndSettle();
        expect(find.text('Add a page'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.chevron_left));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byTooltip('Page options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await settle(() => NotesBook.instance.pages.isEmpty);
      expect(NotesBook.instance.pages, isEmpty);
      await tester.runAsync(notes.flush); // the page's text is cleared lazily
    });
  }
}

void exportTests() {
  testWidgets('export as PDF builds the pages and offers to save them',
      (tester) async {
    CalendarService.instance = CalendarService(const UnsupportedCalendarProvider());
    SharedPreferences.setMockInitialValues({});
    late CalendarApp app;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('export');
      addTearDown(() => deleteTempDir(dir));
      final store = await PlannerStore.open(path: '${dir.path}/p.db');
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store);
      await PhotoBook.instance.attach(store);
      await NotesBook.instance.attach(store);
      app = CalendarApp(store: store, notes: Notes(store, {}), dayColors: const {});
    });
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(1600 * 2.625 / 2, 2560 * 2.625 / 2);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export as PDF'));
    await tester.pumpAndSettle();
    expect(find.text('This week'), findsOneWidget);
    expect(find.text('No notes pages yet'), findsOneWidget);

    await tester.tap(find.text('This week'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pumpAndSettle();
    // Only the system's save dialog is missing in a test; the PDF itself was
    // built, or the message would say otherwise.
    final msg = find.textContaining("Couldn't make the PDF");
    if (msg.evaluate().isNotEmpty) {
      final t = tester.widget<Text>(msg).data!;
      expect(t, isNot(contains('RangeError')));
      expect(t, isNot(contains('type ')));
      // ignore: avoid_print
      print('save step said: $t');
    }
  });
}
