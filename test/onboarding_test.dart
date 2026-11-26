import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/onboarding.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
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
  Future<List<CalendarInfo>> listCalendars() async => const [];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      const [];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> _start(WidgetTester tester, Size size,
    {bool welcome = true}) async {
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
    app = CalendarApp(
        store: store, notes: notes, dayColors: const {}, welcome: welcome);
  });
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

void main() {
  // Phone, then tablet: the welcome has to work on both.
  for (final (name, size) in [
    ('phone', const Size(400, 800)),
    ('tablet', const Size(1000, 700)),
  ]) {
    testWidgets('first launch: welcome, then the notebook ($name)',
        (tester) async {
      await _start(tester, size);
      expect(find.text('Your calendar, written by hand'), findsOneWidget);
      expect(find.byTooltip('Menu'), findsNothing);

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Turn the pages'), findsOneWidget);

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Where are your events?'), findsOneWidget);
      expect(find.text('Add a calendar account'), findsOneWidget);
      // Nothing is connected yet, and that is fine.
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Menu'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('onboarding_done'), isTrue);
    });

    testWidgets('Skip jumps to the last page ($name)', (tester) async {
      await _start(tester, size);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      expect(find.text('Where are your events?'), findsOneWidget);
    });
  }

  testWidgets('no welcome when it is not the first launch', (tester) async {
    await _start(tester, const Size(400, 800), welcome: false);
    expect(find.text('Your calendar, written by hand'), findsNothing);
    expect(find.byTooltip('Menu'), findsOneWidget);
  });

  test('shown once, and not to someone who already has an account', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await Onboarding.needed(), isTrue);
    await Onboarding.finish();
    expect(await Onboarding.needed(), isFalse);

    SharedPreferences.setMockInitialValues({
      'caldav_url': 'https://a.org/dav/',
      'caldav_user': 'ann',
      'caldav_pass': 'x',
    });
    await CalendarAccounts.instance.load();
    expect(await Onboarding.needed(), isFalse);
    addTearDown(() async {
      SharedPreferences.setMockInitialValues({});
      await CalendarAccounts.instance.load();
    });
  });
}
