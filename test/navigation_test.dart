import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _EmptyCalendar implements CalendarProvider {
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
      const [];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// The title at the top of the page.
String _title(WidgetTester tester) {
  final menu = find.byTooltip('Menu');
  final row = find.ancestor(of: menu, matching: find.byType(Row)).first;
  final texts = find.descendant(of: row, matching: find.byType(Text));
  return tester.widget<Text>(texts.first).data!;
}

Future<void> _start(WidgetTester tester) async {
  CalendarService.instance = CalendarService(_EmptyCalendar());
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
    await EffectsSettings.instance.load();
    await InkSettings.instance.load();
    await InkBook.instance.attach(store);
    app = CalendarApp(store: store, notes: notes, dayColors: const {});
  });
  // A phone: pages slide, so several turns can follow each other quickly.
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = const Size(1080, 2340);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyEvent(k);
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, item));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Week in the menu opens the month on screen, as zooming does',
      (tester) async {
    await _start(tester);
    final now = DateTime.now();
    final target = DateTime(now.year, now.month + 4);
    await _key(tester, LogicalKeyboardKey.arrowUp); // to the month
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(_title(tester), '${monthNames[target.month - 1]} ${target.year}');
    await _menu(tester, 'Week');
    expect(_title(tester), contains(monthNames[target.month - 1]));
  });

  testWidgets('Month in the menu opens the year on screen, as zooming does',
      (tester) async {
    await _start(tester);
    final now = DateTime.now();
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp); // to the year
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_title(tester), '${now.year + 1}');
    await _menu(tester, 'Month');
    expect(_title(tester), '${monthNames[now.month - 1]} ${now.year + 1}');
  });

  testWidgets('back to the week left open when its month is on screen',
      (tester) async {
    await _start(tester);
    final week = _title(tester);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _menu(tester, 'Week');
    expect(_title(tester), week);
  });

  testWidgets('the month layout button and settings change the same thing',
      (tester) async {
    await _start(tester);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await tester.tap(find.byTooltip('Calendar grid'));
    await tester.pumpAndSettle();
    expect(EffectsSettings.instance.monthGrid, isTrue);
    // Settings switches back: the page follows.
    await EffectsSettings.instance.setMonthGrid(false);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Calendar grid'), findsOneWidget);
  });

  testWidgets('the notes offer no Today', (tester) async {
    await _start(tester);
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Today'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Today'), findsNothing);
  });

  testWidgets('Month notes keep their cursor when the page rebuilds',
      (tester) async {
    await _start(tester);
    // A tablet, where the month's notes are on the right-hand page.
    tester.view.devicePixelRatio = 2.0;
    tester.view.physicalSize = const Size(2360, 1640);
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.arrowUp); // to the month
    final field = find.descendant(
        of: find.ancestor(of: find.text('NOTES'), matching: find.byType(Column)).first,
        matching: find.byType(TextField));
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'Buy flowers');
    await tester.pump();
    final before = tester.widget<TextField>(field).controller!;
    // The keyboard coming up rebuilds the page.
    tester.view.viewInsets = const FakeViewPadding(bottom: 400 * 2.0);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump(const Duration(milliseconds: 300));
    final after = tester.widget<TextField>(field).controller!;
    expect(identical(before, after), isTrue);
    expect(after.selection.isValid, isTrue);
    await tester.pump(const Duration(seconds: 1)); // the note's save timer
  });
}
