import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A calendar whose calendar list, details or update can be made to fail.
class _Calendar implements CalendarProvider {
  _Calendar(this.events);
  final List<CalendarEvent> events;
  bool failCalendars = false, failDetails = false, failUpdate = false;
  final updates = <({String? title, String? description, String? location, EventExtras? extras})>[];

  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;
  @override
  Future<List<CalendarInfo>> listCalendars() async {
    if (failCalendars) throw const CalendarException('Server said no (503)');
    return [const CalendarInfo(id: 'c', name: 'Cal')];
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      [for (final e in events) if (e.start.isBefore(end) && e.end.isAfter(start)) e];

  @override
  Future<void> updateEvent(
    CalendarEvent event, {
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
  }) async {
    if (failUpdate) throw const CalendarException('Could not reach Google');
    updates.add((title: title, description: description, location: location, extras: extras));
  }

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    if (failDetails) throw const CalendarException('offline');
    return event.copyWith(
        extras: const EventExtras(reminders: [Duration(minutes: 10)], repeat: 'FREQ=WEEKLY'),
        recurring: true);
  }

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  late _Calendar cal;

  Future<void> open(WidgetTester tester, {void Function(_Calendar)? setUp}) async {
    cal = _Calendar([
      CalendarEvent(
          id: 'dentist',
          calendarId: 'c',
          title: 'Dentist',
          start: monday.add(const Duration(hours: 9)),
          end: monday.add(const Duration(hours: 10))),
    ]);
    setUp?.call(cal);
    CalendarService.instance = CalendarService(cal);
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
    SharedPreferences.setMockInitialValues({});
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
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
    tester.view.physicalSize = const Size(2100, 3360);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
  }

  Finder field(String text) =>
      find.byWidgetPredicate((w) => w is TextField && w.controller?.text == text);

  Future<void> openDetails(WidgetTester tester) async {
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
  }

  testWidgets('notes keep to the ruled lines at a bigger system text size',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester);
    final notes =
        find.byWidgetPredicate((w) => w is TextField && w.maxLines == null).first;
    await tester.tap(notes);
    await tester.pumpAndSettle();
    await tester.enterText(notes, 'one\ntwo\nthree');
    await tester.pumpAndSettle();
    final ed = tester.allRenderObjects
        .whereType<RenderEditable>()
        .firstWhere((r) => r.text?.toPlainText() == 'one\ntwo\nthree');
    final a = ed.getLocalRectForCaret(const TextPosition(offset: 0));
    final b = ed.getLocalRectForCaret(const TextPosition(offset: 8));
    // Line to line exactly one rule apart (28 normally, 36 while typing on
    // a phone), not 30% more.
    expect(b.top - a.top, anyOf(closeTo(56, 0.01), closeTo(72, 0.01)));
    expect(a.height, lessThan(28));
    // Lets the typed note's delayed save run.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the calendar picker failing says why', (tester) async {
    await open(tester, setUp: (c) => c.failCalendars = true);
    expect(find.textContaining('goes to the default calendar'), findsOneWidget);
    expect(find.textContaining('Server said no (503)'), findsOneWidget);
  });

  testWidgets('details that cannot be loaded are not shown as "no repeat", '
      'and saving leaves them alone', (tester) async {
    await open(tester, setUp: (c) => c.failDetails = true);
    await openDetails(tester);
    expect(find.textContaining('could not be loaded'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);
    expect(find.text('Does not repeat'), findsNothing);
    expect(find.text('None'), findsNothing);

    await tester.enterText(find.widgetWithText(TextField, 'Dentist').first, 'Dentist 2');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final x = cal.updates.single.extras;
    expect(x?.repeat, isNull, reason: 'not overwritten');
    expect(x?.reminders, isNull, reason: 'not overwritten');
  });

  testWidgets('Try again loads the details', (tester) async {
    await open(tester, setUp: (c) => c.failDetails = true);
    await openDetails(tester);
    cal.failDetails = false;
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not be loaded'), findsNothing);
    expect(find.text('10 min before'), findsOneWidget);
    expect(find.text('Every week'), findsOneWidget);
  });

  testWidgets('a failed save from the details keeps the editor and every field',
      (tester) async {
    await open(tester, setUp: (c) => c.failUpdate = true);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Dentist').last,
        'Dentist, new');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    // The error is shown, with a way to send it all again.
    expect(find.textContaining('Could not reach Google'), findsOneWidget);
    // The sheet is closed, but the editor on the line stays open, and
    // "Try again" sends everything typed in the sheet.
    expect(field('Dentist'), findsOneWidget, reason: 'editor still open');
    cal.failUpdate = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(cal.updates.single.title, 'Dentist, new');
  });
}
