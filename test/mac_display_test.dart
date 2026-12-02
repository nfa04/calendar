// On a Mac the app shows the two-page book (the phone shows one narrow
// page), so its own layout must show every event at every window size.
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Calendar implements CalendarProvider {
  _Calendar(this.events);
  final List<CalendarEvent> events;
  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => false;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;
  @override
  Future<List<CalendarInfo>> listCalendars() async =>
      [const CalendarInfo(id: 'google:me@x.com', name: 'Me', colorHex: '#4285F4')];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async => [
        for (final e in events)
          if (e.start.isBefore(end) && (e.end.isAfter(start) || e.start == start)) e,
      ];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  DateTime at(int day, int h, [int m = 0]) =>
      DateTime(monday.year, monday.month, monday.day + day, h, m);
  CalendarEvent ev(String title, DateTime s, DateTime e, {bool allDay = false}) =>
      CalendarEvent(
          id: title, calendarId: 'google:me@x.com', title: title,
          start: s, end: e, isAllDay: allDay);

  // A realistic week: one or two things a day, all-day ones, one across
  // midnight, one late at night.
  final week = [
    ev('Dentist', at(0, 9), at(0, 10)),
    ev('Lunch with Anna', at(1, 12), at(1, 13)),
    ev('Holiday', at(2, 0), at(3, 0), allDay: true),
    ev('Yoga', at(2, 18), at(2, 19)),
    ev('Night train', at(3, 22), at(4, 6)),
    ev('Late call', at(4, 23, 30), at(5, 0)),
    ev('Trip', at(5, 0), at(7, 0), allDay: true),
  ];

  /// [title] drawn wide enough to read (not squeezed to "…") and on screen.
  Finder shown(String title) => find.byWidgetPredicate((w) {
        if (w is! RichText || !w.text.toPlainText().contains(title)) return false;
        return true;
      });
  Size screen = Size.zero;
  bool readable(WidgetTester tester, String title) {
    for (final e in shown(title).evaluate()) {
      final box = e.renderObject! as RenderBox;
      if (!box.hasSize || !box.attached) continue;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (box.size.width >= 24 && r.overlaps(Offset.zero & screen)) return true;
    }
    return false;
  }

  Future<void> open(WidgetTester tester, Size window,
      {bool grid = false, int zoomOut = 0}) async {
    screen = window;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    CalendarService.instance = CalendarService(_Calendar(week));
    SharedPreferences.setMockInitialValues({});
    final orig = FlutterError.onError;
    final problems = <String>[];
    FlutterError.onError = (d) {
      if (d.toString().contains('overflowed')) return; // wide test font
      problems.add(d.toString());
    };
    late CalendarApp app;
    await tester.runAsync(() async {
      final store = await PlannerStore.open(path: inMemoryDatabasePath);
      final notes = Notes(store, await store.loadNotes());
      await FontSettings.instance.load();
      await ThemeSettings.instance.load();
      await InkSettings.instance.load();
      await InkBook.instance.attach(store);
      await EffectsSettings.instance.load();
      await EffectsSettings.instance.setMonthGrid(grid);
      app = CalendarApp(store: store, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = window * 2;
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    for (var i = 0; i < zoomOut; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    FlutterError.onError = orig;
    debugDefaultTargetPlatformOverride = null;
    expect(problems, isEmpty);
  }

  // From a small window to a big screen (logical points).
  for (final window in const [
    Size(1920, 1080),
    Size(1728, 1117), // MacBook Pro 16"
    Size(1512, 982), // MacBook Pro 14"
    Size(1470, 956), // MacBook Air 15"
    Size(1440, 900),
    Size(1280, 800), // MacBook Air 13" (older)
    Size(1024, 700),
    Size(800, 600),
    Size(700, 500),
  ]) {
    testWidgets('week view: events show in a ${window.width.toInt()}x'
        '${window.height.toInt()} Mac window', (tester) async {
      await open(tester, window);
      addTearDown(tester.view.reset);
      final missing = [
        for (final e in week)
          if (!readable(tester, e.title)) e.title,
      ];
      if (window.height >= 800) {
        expect(missing, isEmpty);
      } else {
        // Short days: the first of each day shows, the rest are "+n" away;
        // no day with events looks empty.
        expect(missing, isNot(contains(anyOf('Dentist', 'Lunch with Anna',
            'Holiday', 'Night train', 'Trip'))));
        final plus = find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == '+1');
        expect(plus, findsNWidgets(2));
        // "+1" opens the day: Wednesday's second event appears.
        await tester.tap(plus.first);
        await tester.pumpAndSettle();
        expect(readable(tester, 'Yoga'), isTrue);
      }
    });
  }

  // Month (as a list and as a grid) and year: each day with events shows
  // the first of them, in every window. (A cell may be too small for more.)
  for (final window in const [Size(1440, 900), Size(1280, 800), Size(1024, 700)]) {
    for (final grid in [false, true]) {
      testWidgets('month ${grid ? 'grid' : 'list'}: each day with events shows one '
          'in a ${window.width.toInt()}x${window.height.toInt()} Mac window', (tester) async {
        await open(tester, window, grid: grid, zoomOut: 1);
        addTearDown(tester.view.reset);
        // The month shown is the one holding this week's Thursday.
        final thursday = at(3, 12);
        final inMonth = {
          for (final e in week)
            for (var d = e.start;
                d.isBefore(e.end) || d == e.start;
                d = DateTime(d.year, d.month, d.day + 1))
              if (d.month == thursday.month) e.title,
        };
        final missing = [
          for (final t in inMonth)
            if (!readable(tester, t)) t,
        ];
        if (grid && missing.isNotEmpty) {
          // Cells too narrow for titles: a mark per event instead.
          final marks = find.byWidgetPredicate((w) =>
              w.runtimeType.toString() == '_CalendarChip' &&
              (w as dynamic).color != null);
          expect(marks.evaluate().length, greaterThanOrEqualTo(inMonth.length),
              reason: 'no day with events may look empty');
          return;
        }
        expect(missing, isEmpty);
      });
    }
  }
}
