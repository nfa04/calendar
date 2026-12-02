// The lasting status line, the Problems list, retry back-off, the clock
// moving on and startup errors.
import 'dart:convert';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/settings_page.dart';
import 'package:calendar_masha/status_line.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoDevice implements CalendarProvider {
  @override
  bool get isAvailable => false;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

const _sizes = {
  'Mac': Size(1280, 800),
  'iPad portrait': Size(1024, 1366),
  'iPad landscape': Size(1366, 1024),
  'tablet two pages': Size(1280, 800),
  'small window': Size(360, 640),
};

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    ProblemCenter.instance.reset();
    ConnectionStatus.instance.reset();
    ProblemCenter.instance.retryCalendar = null;
    CalendarOutbox.instance.queued.value = 0;
    AppClock.reset();
    L10n.setLocale(const Locale('en'));
  });
  tearDown(() {
    AppClock.reset();
    L10n.setLocale(const Locale('en'));
  });

  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: child)),
      );

  Future<void> size(WidgetTester t, Size s) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = s;
    addTearDown(t.view.reset);
  }

  group('status line', () {
    testWidgets('shows nothing while all is fine', (t) async {
      await size(t, _sizes['Mac']!);
      await t.pumpWidget(host(const StatusLine()));
      expect(find.byKey(const ValueKey('status-line')), findsNothing);
    });

    for (final MapEntry(:key, :value) in _sizes.entries) {
      for (final de in [false, true]) {
        testWidgets('problem with reason, button, close: $key ${de ? 'German' : 'English'}',
            (t) async {
          await size(t, value);
          L10n.setLocale(Locale(de ? 'de' : 'en'));
          var retried = 0;
          ProblemCenter.instance.retryCalendar = () async => retried++;
          ProblemCenter.instance.report(Problem(
            id: 'calendar-read',
            source: 'calendar',
            message: tr('Calendar problem: {error}', {
              'error': 'Google answered 500 and a long explanation ' * 3,
            }),
            detail: 'HTTP 500 detail',
          ));
          ConnectionStatus.instance.markOffline();
          CalendarOutbox.instance.queued.value = 3;
          await t.pumpWidget(host(const StatusLine()));
          expect(find.byKey(const ValueKey('status-line')), findsOneWidget);
          expect(find.textContaining('Google answered 500'), findsOneWidget);
          expect(find.text(de ? 'Nochmals versuchen' : 'Try again'), findsOneWidget);
          expect(find.byIcon(Icons.close), findsOneWidget);
          // The button re-reads.
          await t.tap(find.text(de ? 'Nochmals versuchen' : 'Try again'));
          await t.pump();
          expect(retried, 1);
          // A tap opens all of them, with copyable details.
          await t.tap(find.byKey(const ValueKey('status-line')));
          await t.pumpAndSettle();
          expect(find.text(de ? 'Probleme' : 'Problems'), findsOneWidget);
          expect(find.text('HTTP 500 detail'), findsOneWidget);
          expect(find.text(de ? 'Details kopieren' : 'Copy details'), findsWidgets);
          expect(
              find.textContaining(de ? '3 Änderungen warten' : '3 changes waiting'),
              findsOneWidget);
          await t.tap(find.text(de ? 'Schliessen' : 'Close').last);
          await t.pumpAndSettle();
          // Close.
          await t.tap(find.byIcon(Icons.close));
          await t.pump();
          expect(ProblemCenter.instance.active, isEmpty);
        });
      }
    }

    testWidgets('offline is grey with the time and the waiting changes', (t) async {
      await size(t, _sizes['Mac']!);
      AppClock.now = () => DateTime(2026, 12, 2, 9, 41);
      ConnectionStatus.instance.markOnline();
      ConnectionStatus.instance.markOffline();
      CalendarOutbox.instance.queued.value = 1;
      await t.pumpWidget(host(const StatusLine()));
      expect(find.textContaining('Offline · events from 09:41'), findsOneWidget);
      expect(find.textContaining('1 change waiting'), findsOneWidget);
      final m = t.widget<Material>(find.byKey(const ValueKey('status-line')));
      expect(m.color, const Color(0xFFEDEDEF));
      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets('after 10 minutes offline it becomes a red problem', (t) async {
      await size(t, _sizes['Mac']!);
      var now = DateTime(2026, 12, 2, 9, 0);
      AppClock.now = () => now;
      ConnectionStatus.instance.markOffline();
      await t.pumpWidget(host(const StatusLine()));
      expect(find.textContaining('Offline'), findsOneWidget);
      now = now.add(const Duration(minutes: 11));
      await t.pump(const Duration(seconds: 21));
      expect(find.textContaining('No connection for 11 minutes'), findsOneWidget);
      expect(t.widget<Material>(find.byKey(const ValueKey('status-line'))).color,
          const Color(0xFFFBE3E1));
      // Back online: gone.
      ConnectionStatus.instance.markOnline();
      await t.pump();
      expect(find.byKey(const ValueKey('status-line')), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  });

  group('startup error screen', () {
    testWidgets('plain message and copy button, no storage', (t) async {
      await t.pumpWidget(const StartupErrorApp(error: 'boom\nstack'));
      expect(find.text('The app could not start.'), findsOneWidget);
      expect(find.text('Copy details'), findsOneWidget);
      expect(find.text('boom\nstack'), findsOneWidget);
    });
  });

  group('uncaught errors', () {
    test('FlutterError and platform errors reach the problem centre', () {
      final oldFlutter = FlutterError.onError;
      final oldPlatform = PlatformDispatcher.instance.onError;
      addTearDown(() {
        FlutterError.onError = oldFlutter;
        PlatformDispatcher.instance.onError = oldPlatform;
      });
      FlutterError.onError = (_) {}; // stands in for the default printer
      installErrorHandlers();
      FlutterError.onError!(FlutterErrorDetails(exception: StateError('a')));
      expect(ProblemCenter.instance.active.single.source, 'app');
      expect(ProblemCenter.instance.active.single.detail, contains('Bad state: a'));
      PlatformDispatcher.instance.onError!(ArgumentError('b'), StackTrace.current);
      expect(ProblemCenter.instance.active.length, 2);
    });
  });

  // The platform override must be gone before the test body ends.
  void bookTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (t) async {
        final orig = FlutterError.onError;
        try {
          await body(t);
        } finally {
          FlutterError.onError = orig;
          debugDefaultTargetPlatformOverride = null;
        }
      });

  group('the book', () {
    var fail = false;
    var eventReads = 0;
    var title = 'Dentist';
    var sameDay = 1;

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 15; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> open(WidgetTester tester, Size window, {bool grid = false, int events = 1}) async {
      fail = false;
      eventReads = 0;
      sameDay = events;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues(
          {'google_refresh': 'rt', 'google_email': 'me@x.com'});
      final orig = FlutterError.onError;
      FlutterError.onError = (d) {
        if (d.toString().contains('overflowed')) return;
        orig?.call(d);
      };
      addTearDown(() => FlutterError.onError = orig);
      final now = DateTime.now();
      final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
      final client = MockClient((r) async {
        http.Response json(Object o, [int s = 200]) => http.Response(jsonEncode(o), s,
            headers: {'content-type': 'application/json'});
        if (r.url.host == 'oauth2.googleapis.com') {
          return json({'access_token': 'at', 'expires_in': 3600});
        }
        final path = r.url.path.replaceFirst('/calendar/v3', '');
        if (path == '/users/me/calendarList') {
          return json({
            'items': [
              {'id': 'me@x.com', 'summary': 'Me', 'accessRole': 'owner'}
            ]
          });
        }
        if (path.endsWith('/events')) {
          eventReads++;
          if (fail) return json({'error': {'message': 'Backend Error'}}, 500);
          // Many events: today, which is certainly in the month shown.
          final day = sameDay > 1 ? DateTime(now.year, now.month, now.day) : monday;
          String at(int h) => DateTime(day.year, day.month, day.day, h)
              .toUtc()
              .toIso8601String();
          return json({
            'items': [
              for (var i = 0; i < sameDay; i++)
                {
                  'id': 'e$i',
                  'summary': i == 0 ? title : 'Other $i',
                  'start': {'dateTime': at(8 + i)},
                  'end': {'dateTime': at(9 + i)},
                }
            ]
          });
        }
        return json({});
      });
      late CalendarApp app;
      await tester.runAsync(() async {
        final accounts = CalendarAccounts(
          firstDav: CalDavProvider(),
          firstGoogle:
              GoogleCalendarProvider(clientId: 'id', clientSecret: 's', client: client),
        );
        await accounts.load();
        CalendarService.instance = CalendarService(
            CompositeCalendarProvider(device: _NoDevice(), accounts: accounts));
        final store = await PlannerStore.open(path: inMemoryDatabasePath);
        CalendarOutbox.instance.attach(store);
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
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
    }

    Finder shown(String s) => find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(s));

    for (final MapEntry(:key, :value) in _sizes.entries) {
      if (key == 'small window') continue; // the week is a phone page there
      bookTest('a failed read keeps the events, shows the problem, retries, clears: $key',
          (tester) async {
        await open(tester, value);
        expect(shown('Dentist'), findsOneWidget);
        expect(find.byKey(const ValueKey('status-line')), findsNothing);

        fail = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await settle(tester);
        expect(find.byKey(const ValueKey('status-line')), findsOneWidget,
            reason: 'the problem stays on the page, no 4-second snack bar');
        expect(shown('Dentist'), findsOneWidget, reason: 'the last events stay');
        // Retried after 15 s, without waiting for the 5-minute timer; and it
        // does not hide meanwhile.
        final before = eventReads;
        await tester.pump(const Duration(seconds: 16));
        await settle(tester);
        expect(eventReads, greaterThan(before), reason: 'short back-off retry');
        expect(find.byKey(const ValueKey('status-line')), findsOneWidget,
            reason: 'does not auto-hide');

        // The server is back: the next retry clears the problem.
        fail = false;
        await tester.pump(const Duration(seconds: 31));
        await settle(tester);
        expect(find.byKey(const ValueKey('status-line')), findsNothing);
        expect(ProblemCenter.instance.active, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    bookTest('Try again re-reads at once', (tester) async {
      await open(tester, _sizes['Mac']!);
      fail = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      fail = false;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(find.byKey(const ValueKey('status-line')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    bookTest('Settings lists the problem and shows the reason for a failure',
        (tester) async {
      await open(tester, _sizes['Mac']!);
      ProblemCenter.instance.report(const Problem(
          id: 'x', source: 'app', message: 'Something odd', detail: 'the details'));
      tester.state<NavigatorState>(find.byType(Navigator)).push(
          MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
      await settle(tester);
      expect(find.text('PROBLEMS'), findsOneWidget);
      expect(find.text('Something odd'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    bookTest('month grid on a phone says "+n" when a day has more than six events',
        (tester) async {
      await open(tester, _sizes['small window']!, grid: true, events: 8);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(find.text('+2'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    bookTest('today moves on at midnight: this week becomes the new week',
        (tester) async {
      // Sunday 6 December 2026, half a minute before midnight.
      var fake = DateTime(2026, 12, 6, 23, 59, 30);
      AppClock.now = () => fake;
      await open(tester, _sizes['Mac']!);
      expect(find.textContaining('November 30'), findsWidgets);
      fake = DateTime(2026, 12, 7, 0, 0, 5);
      await tester.pump(const Duration(seconds: 40));
      await settle(tester);
      expect(find.textContaining('December 7'), findsWidgets);
      expect(find.textContaining('November 30'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    bookTest('a week she browsed to stays when midnight passes', (tester) async {
      var fake = DateTime(2026, 12, 6, 23, 59, 30);
      AppClock.now = () => fake;
      await open(tester, _sizes['Mac']!);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      expect(find.textContaining('December 7'), findsWidgets);
      fake = DateTime(2026, 12, 7, 0, 0, 5);
      await tester.pump(const Duration(seconds: 40));
      await settle(tester);
      expect(find.textContaining('December 7'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
