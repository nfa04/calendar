import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A calendar with [perDay] events on every day.
class _FakeCalendar implements CalendarProvider {
  _FakeCalendar(this.perDay);
  final int perDay;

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
      [
        for (
          var d = start;
          d.isBefore(end);
          d = DateTime(d.year, d.month, d.day + 1)
        )
          for (var i = 0; i < perDay; i++)
            CalendarEvent(
              id: '$d/$i',
              calendarId: 'c',
              title: 'Event $i',
              start: DateTime(d.year, d.month, d.day, 9 + i),
              end: DateTime(d.year, d.month, d.day, 10 + i),
            ),
      ];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  for (final (device, size) in [
    ('phone', const Size(1080, 2340)),
    ('tablet', const Size(1600 * 2.625 / 2, 2560 * 2.625 / 2)),
  ]) {
    for (final perDay in [0, 2, 8]) {
      testWidgets(
        '$device: focused day keeps its size under the keyboard ($perDay events/day)',
        (tester) async {
          CalendarService.instance = CalendarService(_FakeCalendar(perDay));
          SharedPreferences.setMockInitialValues({});
          final orig = FlutterError.onError;
          FlutterError.onError = (d) {
            // The test font is much wider than real ones.
            if (d.toString().contains('overflowed')) return;
            orig?.call(d);
          };
          addTearDown(() => FlutterError.onError = orig);
          late CalendarApp app;
          await tester.runAsync(() async {
            final store = await PlannerStore.open(path: inMemoryDatabasePath);
            final notes = Notes(store, await store.loadNotes());
            await FontSettings.instance.load();
            await ThemeSettings.instance.load();
            await InkSettings.instance.load();
            await InkBook.instance.attach(store);
            app = CalendarApp(store: store, notes: notes, dayColors: const {});
          });
          tester.view.devicePixelRatio = 2.625;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(app);
          await tester.pumpAndSettle();

          Future<void> run(int field, double kb) async {
            tester.view.resetViewInsets();
            FocusManager.instance.primaryFocus?.unfocus();
            await tester.pumpAndSettle();
            final notes = field.isOdd ? field : field + 1;
            final normal = tester
                .getRect(find.byType(TextField).at(notes))
                .height;
            await tester.tap(find.byType(TextField).at(field));
            await tester.pump();
            tester.view.viewInsets = FakeViewPadding(bottom: kb * 2.625);
            await tester.pumpAndSettle();
            // The day being typed in keeps its size and sits above the keyboard.
            final r = tester.getRect(find.byType(TextField).at(notes));
            expect(r.height, closeTo(normal, 1));
            expect(r.bottom, lessThanOrEqualTo(size.height / 2.625 - kb));
          }

          await run(7, 300);
          await run(7, 420);
          await run(0, 420);
          await run(3, 420);
          if (device == 'tablet') await run(13, 420);
        },
      );
    }
  }
}
