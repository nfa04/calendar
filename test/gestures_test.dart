import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:calendar_masha/zoom_gesture.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
    const CalendarInfo(id: 'c', name: 'Cal', readOnly: false),
  ];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      const [];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

String _title(WidgetTester tester) {
  final menu = find.byTooltip('Menu');
  final row = find.ancestor(of: menu, matching: find.byType(Row)).first;
  final texts = find.descendant(of: row, matching: find.byType(Text));
  return tester.widget<Text>(texts.first).data!;
}

final _area = find.byType(ZoomGesture);

const _devices = [
  ('phone', Size(1080, 2340), 2.625),
  ('tablet', Size(2100, 3360), 2.625),
  ('iPad landscape', Size(2732, 2048), 2.0),
];

Future<void> _open(WidgetTester tester, Size size, double ratio,
    {Map<String, Object> prefs = const {}}) async {
  CalendarService.instance = CalendarService(_Calendar());
  SharedPreferences.setMockInitialValues(prefs);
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
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  // The pen is a singleton: leave it off for the next test.
  addTearDown(() {
    if (InkSettings.instance.penOn) InkSettings.instance.togglePen();
  });
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

/// A quick sideways flick across the middle of the page.
Future<void> _flick(WidgetTester tester, int dir) => tester.fling(
  _area,
  Offset(-dir * 200.0, 0),
  1500,
);

/// A slow drag over [fraction] of the page, held still before letting go.
Future<void> _slowDrag(WidgetTester tester, int dir, double fraction,
    {Offset? from}) async {
  final w = tester.getSize(_area).width;
  final g = await tester.startGesture(from ?? tester.getCenter(_area));
  const steps = 20;
  for (var i = 1; i <= steps; i++) {
    await g.moveBy(Offset(-dir * w * fraction / steps, 0),
        timeStamp: Duration(milliseconds: 30 * i));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await g.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 1200));
  await g.up(timeStamp: const Duration(milliseconds: 1300));
  await tester.pumpAndSettle();
}

/// Steps back [n] times with the header's arrow, settling after each.
Future<void> _back(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.tap(find.byTooltip('Previous'));
    await tester.pumpAndSettle();
  }
}

/// Two fingers closing in (or spreading when [spread]) on the page.
Future<void> _pinch(WidgetTester tester, {bool spread = false}) async {
  final c = tester.getCenter(_area);
  final a = await tester.startGesture(c + const Offset(-20, -120), pointer: 7);
  final b = await tester.startGesture(c + const Offset(20, 120), pointer: 8);
  final d = spread ? 12.0 : -12.0;
  for (var i = 0; i < 8; i++) {
    await a.moveBy(Offset(0, -d));
    await b.moveBy(Offset(0, d));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await a.up();
  await b.up();
  await tester.pumpAndSettle();
}

void main() {
  for (final (device, size, ratio) in _devices) {
    for (final view in ['Week', 'Month', 'Year']) {
      testWidgets('$device, $view: flicks, slow drags and arrows turn',
          (tester) async {
        await _open(tester, size, ratio);
        if (view == 'Month') await _pinch(tester);
        if (view == 'Year') {
          await _pinch(tester);
          await _pinch(tester);
        }
        final start = _title(tester);

        await _flick(tester, 1);
        await tester.pumpAndSettle();
        final next = _title(tester);
        expect(next, isNot(start), reason: 'flick forwards');
        await _flick(tester, -1);
        await tester.pumpAndSettle();
        expect(_title(tester), start, reason: 'flick back');

        await _slowDrag(tester, 1, 0.6);
        expect(_title(tester), next, reason: 'slow drag over half the page');
        await _slowDrag(tester, -1, 0.6);
        expect(_title(tester), start, reason: 'slow drag back');

        await _slowDrag(tester, 1, 0.1);
        expect(_title(tester), start, reason: 'a nudge springs back');

        await tester.tap(find.byTooltip('Next'));
        await tester.pumpAndSettle();
        expect(_title(tester), next, reason: 'Next arrow');
        await tester.tap(find.byTooltip('Previous'));
        await tester.pumpAndSettle();
        expect(_title(tester), start, reason: 'Previous arrow');

        // Three flicks in quick succession, each before the last has
        // settled: three on.
        for (var i = 0; i < 3; i++) {
          await _flick(tester, 1);
          for (var f = 0; f < 6; f++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        }
        await tester.pumpAndSettle();
        await _back(tester, 3);
        expect(_title(tester), start, reason: 'three quick flicks, three on');
      });
    }

    testWidgets('$device: a swipe that starts on a day\'s text turns, a tap '
        'there still types', (tester) async {
      await _open(tester, size, ratio);
      final start = _title(tester);
      // A day's text field on the open page (empty or not, Android's text
      // fields take a sideways drag that starts on them).
      final field = find.byType(TextField).hitTestable().first;
      await tester.flingFrom(tester.getCenter(field), const Offset(-200, 0), 1500);
      await tester.pumpAndSettle();
      expect(_title(tester), isNot(start), reason: 'flick from the text');
      await tester.tap(find.byTooltip('Previous'));
      await tester.pumpAndSettle();
      expect(_title(tester), start);
      await _slowDrag(tester, 1, 0.5, from: tester.getCenter(field));
      expect(_title(tester), isNot(start), reason: 'slow drag from the text');
      await tester.tap(find.byTooltip('Previous'));
      await tester.pumpAndSettle();

      // A tap there still puts the cursor in it.
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'typing');
      expect(_title(tester), start);
    });

    testWidgets('$device: dragging up and down never turns', (tester) async {
      await _open(tester, size, ratio);
      final start = _title(tester);
      await tester.fling(_area, const Offset(20, -300), 1500);
      await tester.pumpAndSettle();
      await tester.fling(_area, const Offset(-20, 300), 1500);
      await tester.pumpAndSettle();
      expect(_title(tester), start);
    });

    testWidgets('$device: pinching zooms out to month and year and back',
        (tester) async {
      await _open(tester, size, ratio);
      final week = _title(tester);
      final now = DateTime.now();
      await _pinch(tester);
      expect(_title(tester), contains('${now.year}'));
      expect(_title(tester), isNot(week));
      final month = _title(tester);
      await _pinch(tester);
      expect(_title(tester), '${now.year}');
      await _pinch(tester, spread: true);
      expect(_title(tester), month);
      await _pinch(tester, spread: true);
      expect(_title(tester), week);
    });

    testWidgets('$device: a long press on the title goes back to today',
        (tester) async {
      await _open(tester, size, ratio);
      final today = _title(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('Next'));
        await tester.pumpAndSettle();
      }
      expect(_title(tester), isNot(today));
      await tester.longPress(find.text(_title(tester)).first);
      await tester.pumpAndSettle();
      expect(_title(tester), today);
    });

    testWidgets('$device: days in the month take long presses and taps',
        (tester) async {
      await _open(tester, size, ratio);
      await _pinch(tester);
      // The 15th: well inside the month whatever the layout.
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, 15);
      await tester.longPress(find.text('15').first);
      await tester.pumpAndSettle();
      expect(find.byType(ModalBarrier), findsAtLeastNWidgets(2),
          reason: 'long press picks a colour');
      Navigator.of(tester.element(find.byType(ModalBarrier).last)).pop();
      await tester.pumpAndSettle();
      // An empty day opens its week.
      await tester.tap(find.text('15').first);
      await tester.pumpAndSettle();
      final monday = DateTime(day.year, day.month, day.day - (day.weekday - 1));
      expect(_title(tester), contains(monthDay(monday)), reason: 'tap');
    });

    testWidgets('$device: tapping a month in the year opens it',
        (tester) async {
      await _open(tester, size, ratio);
      await _pinch(tester);
      await _pinch(tester);
      final now = DateTime.now();
      expect(_title(tester), '${now.year}');
      await tester.tap(find.text('March').first);
      await tester.pumpAndSettle();
      expect(_title(tester), 'March ${now.year}');
    });

    testWidgets('$device: with the pen on a finger writes until a pen shows up',
        (tester) async {
      await _open(tester, size, ratio);
      final start = _title(tester);
      await tester.tap(find.byTooltip('Handwriting'));
      await tester.pumpAndSettle();
      expect(InkSettings.instance.penOn, isTrue);
      int count() => InkBook.instance.keys
          .fold(0, (n, k) => n + InkBook.instance.strokesOf(k).length);
      final strokes = count();

      // On a page (not the spine between two), right of its middle.
      final r = tester.getRect(_area);
      final onPage = Offset(r.left + r.width * 0.8, r.center.dy);
      // No pen seen yet: a finger across the page writes, and stays put.
      await _slowDrag(tester, 1, 0.25, from: onPage);
      await tester.runAsync(InkBook.instance.flush);
      expect(_title(tester), start, reason: 'writing does not turn');
      expect(count(), greaterThan(strokes),
          reason: 'the finger wrote');
      // The arrows still turn.
      await tester.tap(find.byTooltip('Next'));
      await tester.pumpAndSettle();
      expect(_title(tester), isNot(start));
      await tester.tap(find.byTooltip('Previous'));
      await tester.pumpAndSettle();

      // A pen touches the page: from then on fingers turn, the pen writes.
      final pen = await tester.startGesture(onPage,
          kind: PointerDeviceKind.stylus, pointer: 20);
      for (var i = 0; i < 10; i++) {
        await pen.moveBy(const Offset(-30, 4));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await pen.up();
      await tester.pump();
      await tester.runAsync(InkBook.instance.flush);
      await tester.pumpAndSettle();
      expect(_title(tester), start, reason: 'the pen writes, never turns');
      expect(InkSettings.instance.fingerDraws, isFalse);
      expect(count(), greaterThan(strokes + 1), reason: 'the pen wrote');
      await _flick(tester, 1);
      await tester.pumpAndSettle();
      expect(_title(tester), isNot(start), reason: 'a finger turns now');
    });
  }
}
