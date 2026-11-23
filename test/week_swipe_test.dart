import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// One event a day, named after its date.
class _Calendar implements CalendarProvider {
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
    const CalendarInfo(id: 'c', name: 'Cal'),
  ];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async => [
    for (var d = start; d.isBefore(end); d = DateTime(d.year, d.month, d.day + 1))
      CalendarEvent(
          id: 'e${d.month}-${d.day}',
          calendarId: 'c',
          title: 'On ${d.month}/${d.day}',
          start: d.add(const Duration(hours: 9)),
          end: d.add(const Duration(hours: 10))),
  ];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  final next = DateTime(monday.year, monday.month, monday.day + 7);
  final pages = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Page');

  Future<void> open(WidgetTester tester) async {
    CalendarService.instance = CalendarService(_Calendar());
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
    tester.view.physicalSize = const Size(1080, 2340);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
  }

  testWidgets('phone: the title takes all the room the buttons leave',
      (tester) async {
    await open(tester);
    // The title's box reaches the first button after it (the pen).
    final title = tester.getRect(find.textContaining(monthDay(monday)).first);
    final pen = tester.getRect(find.byIcon(Icons.edit_outlined));
    expect(title.right, greaterThan(pen.left - 20),
        reason: 'not just half of the free space');
  });

  testWidgets('phone: the next week follows the finger in from the side',
      (tester) async {
    await open(tester);
    expect(pages, findsOneWidget);
    final width = tester.getSize(pages).width;
    final left = tester.getRect(pages).left;

    // Half way: both weeks show, side by side, the next one already with its
    // events.
    final g = await tester.startGesture(tester.getCenter(pages));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(-25, 0), timeStamp: Duration(milliseconds: 40 * i));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(pages, findsNWidgets(2));
    final rects = [for (final e in pages.evaluate()) tester.getRect(find.byWidget(e.widget))]
      ..sort((a, b) => a.left.compareTo(b.left));
    expect(rects.first.left, lessThan(left - 200));
    expect(rects.last.left, lessThan(left + width));
    expect(rects.last.left, greaterThan(rects.first.right));
    expect(find.textContaining('On ${next.month}/${next.day}'), findsOneWidget);

    // Let go past a third: it carries on to the next week.
    // Held still before letting go, so it is the distance that counts.
    await g.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 800));
    await g.up(timeStamp: const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining(monthDay(monday)), findsOneWidget,
        reason: 'still sliding');
    await tester.pumpAndSettle();
    expect(find.textContaining(monthDay(next)), findsOneWidget);
    expect(pages, findsOneWidget);
    expect(tester.getRect(pages).left, closeTo(left, 0.5));
    expect(find.textContaining('On ${next.month}/${next.day}'), findsOneWidget);

    // A little way and let go slowly: it springs back.
    final h = await tester.startGesture(tester.getCenter(pages));
    for (var i = 0; i < 4; i++) {
      await h.moveBy(const Offset(20, 0), timeStamp: Duration(milliseconds: 40 * i));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await h.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 800));
    await h.up(timeStamp: const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.textContaining(monthDay(next)), findsOneWidget);
    expect(tester.getRect(pages).left, closeTo(left, 0.5));

    // The header's arrow slides the week over too.
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(pages, findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(find.textContaining(monthDay(monday)), findsOneWidget);
  });

  testWidgets('phone: the title fades as far as the page has slid', (tester) async {
    await open(tester);
    double opacityOf(DateTime m) {
      final t = find.ancestor(
          of: find.textContaining(monthDay(m)).first, matching: find.byType(Opacity));
      return tester.widget<Opacity>(t.first).opacity;
    }

    expect(find.textContaining(monthDay(next)).evaluate().where((e) =>
        find.ancestor(of: find.byWidget(e.widget), matching: find.byType(Opacity)).evaluate().isNotEmpty),
        isEmpty, reason: 'at rest only this week is titled');

    final width = tester.getSize(pages).width;
    final g = await tester.startGesture(tester.getCenter(pages));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(Offset(-width / 20, 0), timeStamp: Duration(milliseconds: 40 * i));
      await tester.pump(const Duration(milliseconds: 40));
    }
    // About half way: both titles, each about half there.
    expect(opacityOf(monday), closeTo(0.5, 0.1));
    expect(opacityOf(next), closeTo(0.5, 0.1));

    for (var i = 10; i < 15; i++) {
      await g.moveBy(Offset(width / 20, 0), timeStamp: Duration(milliseconds: 40 * i));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(opacityOf(monday), greaterThan(0.6));
    expect(opacityOf(next), lessThan(0.4));

    await g.up();
    await tester.pumpAndSettle();
    // Settled: one title, fully there, whichever week it landed on.
    final titles = [
      for (final e in find.byType(Opacity).evaluate())
        if ((e.widget as Opacity).child is Text) (e.widget as Opacity).opacity
    ];
    expect(titles, [1.0]);
  });

  testWidgets('phone: a long drag keeps finding weeks, and lands several on',
      (tester) async {
    await open(tester);
    final width = tester.getSize(pages).width;
    final left = tester.getRect(pages).left;
    final g = await tester.startGesture(tester.getCenter(pages));
    // Two and a half weeks to the left, in small steps.
    for (var i = 0; i < 50; i++) {
      await g.moveBy(Offset(-width / 20, 0), timeStamp: Duration(milliseconds: 20 * i));
      await tester.pump(const Duration(milliseconds: 20));
      // Never only desk: the screen's width is always covered by pages.
      final rects = [for (final e in pages.evaluate()) tester.getRect(find.byWidget(e.widget))];
      expect(rects, isNotEmpty, reason: 'step $i');
      expect(rects.any((r) => r.left <= left + 20 && r.right >= left + width - 20) ||
          rects.length == 2, isTrue, reason: 'step $i');
    }
    final week2 = DateTime(monday.year, monday.month, monday.day + 14);
    final week3 = DateTime(monday.year, monday.month, monday.day + 21);
    expect(find.textContaining('On ${week2.month}/${week2.day}'), findsOneWidget);
    expect(find.textContaining('On ${week3.month}/${week3.day}'), findsOneWidget);

    // Caught mid-slide and let go: it lands on a week three on.
    await g.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 1800));
    await g.up(timeStamp: const Duration(milliseconds: 1900));
    await tester.pumpAndSettle();
    expect(find.textContaining(monthDay(week3)), findsOneWidget);
    expect(pages, findsOneWidget);
    expect(tester.getRect(pages).left, closeTo(left, 0.5));

    // Two quick taps on the arrow go back two weeks.
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pumpAndSettle();
    final week1 = DateTime(monday.year, monday.month, monday.day + 7);
    expect(find.textContaining(monthDay(week1)), findsOneWidget);
    expect(tester.getRect(pages).left, closeTo(left, 0.5));
  });

  testWidgets('phone: the weeks either side are built before a swipe starts',
      (tester) async {
    await open(tester);
    final all = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_Page', skipOffstage: false);
    expect(pages, findsOneWidget, reason: 'only this week shows');
    expect(all, findsNWidgets(3), reason: 'last and next week wait, hidden');
    final prev = DateTime(monday.year, monday.month, monday.day - 7);
    expect(find.textContaining('On ${prev.month}/${prev.day}', skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('On ${next.month}/${next.day}', skipOffstage: false),
        findsOneWidget);
  });
}
