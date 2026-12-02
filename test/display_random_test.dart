// Seeded random weeks drawn by the real week view at Mac, iPad and Android
// tablet sizes. Every event must appear once on each day it covers (and only
// there), on the right page and week, or be counted in that day's "+n".
// Titles are checked by where they are drawn (the weekday heading above
// them), not by trusting the app's own grouping.
import 'dart:math';

import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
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

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// A device: logical window size, pixel ratio, platform.
class _Device {
  const _Device(this.name, this.size, this.ratio, this.platform, {this.use24h = true});
  final String name;
  final Size size;
  final double ratio;
  final TargetPlatform platform;
  final bool use24h;
}

const _devices = [
  _Device('Mac 2880x1800@2', Size(1440, 900), 2, TargetPlatform.macOS),
  _Device('iPad landscape 2732x2048@2', Size(1366, 1024), 2, TargetPlatform.iOS),
  _Device('iPad portrait 2048x2732@2', Size(1024, 1366), 2, TargetPlatform.iOS, use24h: false),
  _Device('Android tablet landscape 2560x1600@2', Size(1280, 800), 2, TargetPlatform.android),
  _Device('Android tablet portrait 1600x2560@2', Size(800, 1280), 2, TargetPlatform.android,
      use24h: false),
];

class _Seen {
  _Seen(this.text, this.pos, this.size);
  final String text;
  final Offset pos;
  final Size size;
}

/// Like testWidgets, but the platform override is always reset before the
/// test ends (the framework checks that, before tear-downs run).
void testOn(String name, Future<void> Function(WidgetTester) body,
        {bool skip = false}) =>
    testWidgets(name, skip: skip, (t) async {
      final orig = FlutterError.onError;
      try {
        await body(t);
      } finally {
        FlutterError.onError = orig;
        debugDefaultTargetPlatformOverride = null;
      }
    });

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  DateTime day(int week, int d, [int h = 0, int m = 0]) =>
      DateTime(monday.year, monday.month, monday.day + 7 * week + d, h, m);

  /// A random set of events around this week and the next.
  List<CalendarEvent> randomEvents(int seed) {
    final r = Random(seed);
    final out = <CalendarEvent>[];
    var n = 0;
    String title(String extra) =>
        'E${(n++).toString().padLeft(3, '0')} $extra';
    CalendarEvent add(String t, DateTime s, DateTime e, {bool allDay = false}) {
      final ev = CalendarEvent(
          id: t.substring(0, 4),
          calendarId: 'google:me@x.com',
          title: t,
          start: s,
          end: e,
          isAllDay: allDay);
      out.add(ev);
      return ev;
    }

    const words = ['dentist', 'lunch', 'call', 'yoga', 'Ärztin', 'training', 'cafe', 'review'];
    // Ordinary events over two weeks.
    for (var i = 0; i < 18 + r.nextInt(10); i++) {
      final d = r.nextInt(14);
      final h = r.nextInt(23);
      final len = [30, 60, 90, 180][r.nextInt(4)];
      final s = day(0, d, h, [0, 15, 30, 45][r.nextInt(4)]);
      add(title(words[r.nextInt(words.length)]), s, s.add(Duration(minutes: len)));
    }
    // A very full day, in each of the two weeks.
    for (final w in [0, 1]) {
      final d = r.nextInt(7);
      for (var i = 0; i < 10 + r.nextInt(5); i++) {
        final s = day(w, d, 6 + i);
        add(title('busy'), s, s.add(const Duration(minutes: 45)));
      }
    }
    // A long title, and one with no spaces at all.
    final d1 = r.nextInt(14);
    add(title('very long title ' * 12), day(0, d1, 8), day(0, d1, 9));
    add(title('X' * 150), day(0, r.nextInt(14), 14), day(0, d1, 15));
    // Across midnight, ending exactly at midnight, starting at midnight.
    final d2 = r.nextInt(13);
    add(title('night'), day(0, d2, 22), day(0, d2 + 1, 6));
    add(title('to midnight'), day(0, d2, 20), day(0, d2 + 1, 0));
    add(title('from midnight'), day(0, d2 + 1, 0), day(0, d2 + 1, 1));
    add(title('three nights'), day(0, d2, 23, 30), day(0, d2 + 3, 1));
    // Multi-day all-day events, one from the week before, one into the next.
    add(title('holiday'), day(0, -3), day(0, 2), allDay: true);
    final d3 = r.nextInt(5);
    add(title('trip'), day(0, d3), day(0, d3 + 2 + r.nextInt(3)), allDay: true);
    add(title('conference'), day(0, 5), day(1, 2), allDay: true);
    add(title('single all-day'), day(0, r.nextInt(14)), day(0, 0).add(const Duration(days: 15)),
        allDay: true);
    out.removeLast();
    final d4 = r.nextInt(14);
    add(title('single all-day'), day(0, d4), day(0, d4 + 1), allDay: true);
    return out;
  }

  /// Days of week [week] (0..6) that [e] is drawn on.
  Set<int> daysOf(CalendarEvent e, int week) {
    final r = <int>{};
    for (var d = 0; d < 7; d++) {
      final from = day(week, d), to = day(week, d + 1);
      if (e.start.isBefore(to) && from.isBefore(e.end)) r.add(d);
      if (e.start == e.end && e.start == from) r.add(d);
    }
    return r;
  }

  Future<void> open(WidgetTester tester, _Device dev, List<CalendarEvent> events) async {
    debugDefaultTargetPlatformOverride = dev.platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    CalendarService.instance = CalendarService(_Calendar(events));
    SharedPreferences.setMockInitialValues({});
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
      await EffectsSettings.instance.setMonthGrid(false);
      app = CalendarApp(store: store, notes: notes, dayColors: const {});
    });
    tester.view.devicePixelRatio = dev.ratio;
    tester.view.physicalSize = dev.size * dev.ratio;
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = dev.use24h;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(problems, isEmpty);
  }

  List<_Seen> seen(Size window) {
    final out = <_Seen>[];
    for (final e in find.byType(RichText).evaluate()) {
      final b = e.renderObject! as RenderBox;
      if (!b.hasSize || !b.attached) continue;
      final p = b.localToGlobal(Offset.zero);
      final r = p & b.size;
      if (!r.overlaps(Offset.zero & window)) continue;
      final t = (e.widget as RichText).text.toPlainText();
      if (t.trim().isNotEmpty) out.add(_Seen(t, p, b.size));
    }
    return out;
  }

  String clock(DateTime d) {
    final mm = d.minute.toString().padLeft(2, '0');
    if (L10n.use24h) return '${d.hour.toString().padLeft(2, '0')}:$mm';
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:$mm ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  /// Checks the open week (offset [week] from this one); returns the days
  /// that have a "+n".
  Set<int> check(WidgetTester tester, _Device dev, List<CalendarEvent> events, int week,
      String where) {
    final all = seen(dev.size);
    final half = dev.size.width / 2;
    // Weekday headings, each with its date number next to it.
    final heads = <int, _Seen>{};
    for (final s in all) {
      final i = _days.indexOf(s.text);
      if (i >= 0) heads[i] = s;
    }
    expect(heads.keys.toSet(), {0, 1, 2, 3, 4, 5, 6}, reason: '$where: all 7 days shown');
    for (final MapEntry(key: i, value: h) in heads.entries) {
      final date = day(week, i);
      final num = all.where((s) =>
          (s.pos.dy - h.pos.dy).abs() < 24 &&
          s.pos.dx < h.pos.dx &&
          h.pos.dx - s.pos.dx < 80 &&
          s.text.replaceAll('￼', '') == '${date.day}');
      expect(num, isNotEmpty, reason: '$where: ${_days[i]} is the ${date.day}th (right week)');
    }
    int? dayAt(_Seen s) {
      int? best;
      var bestY = -1e9;
      for (final MapEntry(key: i, value: h) in heads.entries) {
        final sameColumn = (h.pos.dx < half) == (s.pos.dx < half);
        if (sameColumn && h.pos.dy <= s.pos.dy + 4 && h.pos.dy > bestY) {
          bestY = h.pos.dy;
          best = i;
        }
      }
      return best;
    }

    final shownTitles = <int, List<String>>{};
    final plus = <int, int>{}; // day -> hidden count
    final titleRe = RegExp(r'^E(\d{3}) ');
    for (final s in all) {
      final m = titleRe.firstMatch(s.text);
      final d = dayAt(s);
      if (m != null) {
        if (s.size.width < 24) continue;
        expect(d, isNotNull, reason: '$where: ${s.text} has a day');
        shownTitles.putIfAbsent(d!, () => []).add(m.group(1)!);
        continue;
      }
      final pm = RegExp(r'^\+(\d+)( more)?$').firstMatch(s.text);
      if (pm != null) {
        plus[dayAt(s)!] = (plus[dayAt(s)] ?? 0) + int.parse(pm.group(1)!);
      } else if (s.text == '+' && dayAt(s) != null) {
        plus[dayAt(s)!] = plus[dayAt(s)] ?? 0;
      }
    }
    final withMore = <int>{};
    for (var d = 0; d < 7; d++) {
      final expected = [
        for (final e in events)
          if (daysOf(e, week).contains(d)) e.title.substring(1, 4),
      ];
      final got = shownTitles[d] ?? [];
      final ctx = '$where ${_days[d]} (${day(week, d).day}.)';
      expect(got.toSet().length, got.length, reason: '$ctx: an event shown twice: $got');
      for (final g in got) {
        expect(expected, contains(g), reason: '$ctx: E$g is not an event of this day');
      }
      final hidden = plus[d] ?? 0;
      if (expected.isNotEmpty) {
        expect(got, isNotEmpty, reason: '$ctx: a day with events must show one');
      }
      expect(got.length + hidden, expected.length,
          reason: '$ctx: shown $got + "+$hidden" must make ${expected.length} ($expected)');
      if (hidden > 0) withMore.add(d);
      // The time of each shown timed event reads in the device's clock.
      for (final s in all) {
        final m = titleRe.firstMatch(s.text);
        if (m == null || dayAt(s) != d || s.size.width < 24) continue;
        final ev = events.firstWhere((e) => e.title.startsWith('E${m.group(1)}'));
        final want = ev.isAllDay ? 'All day' : clock(ev.start);
        final times = all.where((t) =>
            (t.pos.dy - s.pos.dy).abs() < 14 && t.pos.dx < s.pos.dx && t.text == want);
        expect(times, isNotEmpty, reason: '$ctx: E${m.group(1)} shows "$want"');
      }
    }
    return withMore;
  }

  for (final dev in _devices) {
    for (final seed in [1, 2, 3, 4]) {
      testOn('random week, seed $seed, ${dev.name}', (tester) async {
        final events = randomEvents(seed);
        await open(tester, dev, events);
        final more0 = check(tester, dev, events, 0, 'this week');
        // A day with "+n" opens when tapped: then all of its events show.
        if (more0.isNotEmpty) {
          final tap = find.byWidgetPredicate((w) =>
              w is RichText && RegExp(r'^\+(\d+)( more)?$').hasMatch(w.text.toPlainText()));
          await tester.tap(tap.first, warnIfMissed: false);
          await tester.pumpAndSettle();
          expect(find.text('Show less'), findsWidgets, reason: '"+n" opens the day');
          await tester.tap(find.text('Show less').first, warnIfMissed: false);
          await tester.pumpAndSettle();
        }
        // The next week, by the right arrow.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        check(tester, dev, events, 1, 'next week');
      });
    }
  }
}
