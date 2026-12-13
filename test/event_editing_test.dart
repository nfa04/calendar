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

/// A calendar that remembers what was asked of it.
class _Calendar implements CalendarProvider {
  _Calendar(this.events);
  final List<CalendarEvent> events;
  final creates = <({String title, DateTime start, bool allDay, EventExtras extras})>[];
  final updates = <({String? title, DateTime? start, EventExtras? extras,
      List<Attendee>? attendees})>[];

  bool twoCalendars = false;
  final createdIn = <String?>[];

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
    if (twoCalendars) const CalendarInfo(id: 'd', name: 'Other'),
  ];
  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      [for (final e in events) if (e.start.isBefore(end) && e.end.isAfter(start)) e];

  @override
  Future<String> createEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool isAllDay = false,
    String? description,
    String? location,
    String? calendarId,
    List<Attendee> attendees = const [],
    EventExtras extras = const EventExtras(),
  }) async {
    createdIn.add(calendarId);
    creates.add((title: title, start: start, allDay: isAllDay, extras: extras));
    events.add(CalendarEvent(
        id: 'n${creates.length}', calendarId: 'c', title: title, start: start, end: end,
        isAllDay: isAllDay, extras: extras));
    return 'n${creates.length}';
  }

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
    updates.add((title: title, start: start, extras: extras, attendees: attendees));
    final i = events.indexWhere((e) => e.id == event.id);
    events[i] = events[i].copyWith(
        title: title, start: start, end: end, attendees: attendees,
        extras: extras?.over(events[i].extras));
  }

  final deleted = <String>[];
  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    deleted.add(event.id);
    events.removeWhere((e) => e.id == event.id);
  }

  /// Lists leave the extras out; the details have them.
  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async => event.copyWith(
      extras: const EventExtras(
          reminders: [Duration(minutes: 10)], repeat: 'FREQ=WEEKLY', busy: true),
      recurring: true);

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  late _Calendar cal;

  Future<void> open(WidgetTester tester,
      {Size size = const Size(2100, 3360),
      List<Attendee> people = const [],
      bool canChangeOccurrence = true,
      bool twoCalendars = false,
      bool clock24 = true}) async {
    cal = _Calendar([
      CalendarEvent(
          id: 'dentist',
          calendarId: 'c',
          title: 'Dentist',
          attendees: people,
          canChangeOccurrence: canChangeOccurrence,
          start: monday.add(const Duration(hours: 9)),
          end: monday.add(const Duration(hours: 10))),
    ]);
    cal.twoCalendars = twoCalendars;
    CalendarService.instance = CalendarService(cal);
    // Tests run as an Android device, whose clock setting the app follows.
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = clock24;
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);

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
  }

  Finder field(String text) => find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == text);

  testWidgets('an event is edited right on its line', (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    // The line has become the same editor that writes new events.
    expect(field('Dentist'), findsOneWidget);
    expect(find.text('09:00–10:00'), findsOneWidget);

    await tester.enterText(field('Dentist'), 'Dentist, bring card');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(cal.updates.single.title, 'Dentist, bring card');
    expect(cal.updates.single.start, isNull, reason: 'time unchanged');
    expect(field('Dentist, bring card'), findsNothing, reason: 'back to a plain line');
    expect(find.textContaining('Dentist, bring card'), findsOneWidget);
  });

  testWidgets('the colored chip on an edited line moves the event to another calendar',
      (tester) async {
    await open(tester, twoCalendars: true);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    // The other days' empty lines have a chip too: take the one on this line.
    final line = find.ancestor(of: field('Dentist'), matching: find.byType(Row)).first;
    await tester.tap(find.descendant(of: line, matching: find.byType(PopupMenuButton<String>)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    expect(find.text('Move to Other?'), findsOneWidget);
    expect(cal.createdIn, isEmpty, reason: 'asked first');
    await tester.tap(find.text('Move'));
    await tester.pumpAndSettle();
    expect(field('Dentist'), findsOneWidget, reason: 'still editing');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(cal.createdIn, ['d']);
    expect(cal.deleted, ['dentist']);
  });

  testWidgets('people are added in the details, not on the line', (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.person_add_alt_outlined), findsNothing);
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.person_add_alt_outlined), findsOneWidget);
  });

  testWidgets('tapping the names on a line changes who is coming, right away',
      (tester) async {
    await open(tester, people: const [
      Attendee(email: 'anna@example.com', name: 'Anna'),
      Attendee(email: 'ben@example.com', name: 'Ben'),
    ]);
    await tester.runAsync(() => CalendarService.instance.setSendInvites(true));
    await tester.tapOnText(find.textRange.ofSubstring('Ben'));
    await tester.pumpAndSettle();
    expect(find.text('People'), findsOneWidget);
    expect(field('Dentist'), findsNothing, reason: 'not the line editor');

    await tester.tap(find.descendant(
        of: find.widgetWithText(InputChip, 'Ben'), matching: find.byIcon(Icons.clear)));
    await tester.pump();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(cal.updates.single.attendees,
        [const Attendee(email: 'anna@example.com', name: 'Anna')]);
    expect(find.textContaining('Ben'), findsNothing);
  });

  testWidgets('the details sheet removes the event, after asking', (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(cal.deleted, isEmpty, reason: 'asks first');
    await tester.tap(find.text('Really delete'));
    await tester.pumpAndSettle();
    expect(cal.deleted, ['dentist']);
    expect(find.textContaining('Dentist'), findsNothing);
  });

  testWidgets('tapping elsewhere leaves the event as it was', (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Dentist'), 'Changed my mind');
    await tester.pump();
    await tester.tapAt(const Offset(4, 600));
    await tester.pumpAndSettle();
    expect(cal.updates, isEmpty);
    expect(field('Changed my mind'), findsNothing);
    expect(find.textContaining('Dentist'), findsOneWidget);
  });

  testWidgets('the details sheet adds reminders and busy/free, sending only '
      'what changed', (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(find.text('Event details'), findsOneWidget);
    // Loaded from the calendar.
    expect(find.text('10 min before'), findsOneWidget);
    expect(find.text('Every week'), findsOneWidget);

    await tester.tap(find.text('Free'));
    await tester.tap(find.byIcon(Icons.add_alarm_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 day before').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final x = cal.updates.single.extras!;
    expect(x.busy, isFalse);
    expect(x.reminders, [const Duration(minutes: 10), const Duration(days: 1)]);
    expect(x.repeat, isNull, reason: 'not touched');
    expect(x.url, isNull, reason: 'not touched');
  });

  testWidgets('a repeating event its calendar cannot move or delete says so',
      (tester) async {
    await open(tester, canChangeOccurrence: false);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    final delete = find.widgetWithText(TextButton, 'Delete');
    expect(tester.widget<TextButton>(delete).onPressed, isNull);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, '09:00'))
        .onPressed, isNull);
    expect(find.text("Changing the time of a repeating event isn't supported here."),
        findsOneWidget);
    // Once it no longer repeats, its time can change again.
    await tester.tap(find.text('Every week'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Does not repeat').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, '09:00'))
        .onPressed, isNotNull);
  });

  testWidgets('times follow the device clock: 12 hours where it is set so',
      (tester) async {
    await open(tester, clock24: false);
    expect(find.textContaining('9:00 AM'), findsWidgets);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    expect(find.text('9:00 AM–10:00 AM'), findsOneWidget);
  });

  testWidgets('an end before the start blocks saving until it is fixed',
      (tester) async {
    await open(tester);
    await tester.tap(find.textContaining('Dentist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    Future<void> setEnd(String from, String hour) async {
      await tester.tap(find.widgetWithText(TextButton, from));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.keyboard_outlined));
      await tester.pumpAndSettle();
      final fields = find.descendant(
          of: find.byType(Dialog), matching: find.byType(TextField));
      await tester.enterText(fields.at(0), hour);
      await tester.enterText(fields.at(1), '00');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    await setEnd('10:00', '8');
    expect(find.text('Ends before it starts'), findsOneWidget);
    final save = find.widgetWithText(TextButton, 'Save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);

    await setEnd('08:00', '11');
    expect(find.text('Ends before it starts'), findsNothing);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(cal.updates, hasLength(1));
  });

  testWidgets('a new event can be given details before it is added', (tester) async {
    await open(tester);
    final tuesday = find.widgetWithText(TextField, 'New event…').at(1);
    await tester.tap(tuesday);
    await tester.pump();
    await tester.enterText(tuesday, 'Run');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(find.text('New event'), findsOneWidget);

    await tester.tap(find.text('Does not repeat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Every week').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Link'), 'run.example');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Add event'));
    await tester.pumpAndSettle();

    final c = cal.creates.single;
    expect(c.title, 'Run');
    expect(c.allDay, isTrue);
    expect(c.start, monday.add(const Duration(days: 1)));
    expect(c.extras.repeat, 'FREQ=WEEKLY');
    expect(c.extras.url, 'run.example');
    expect(c.extras.reminders, isNull, reason: "the calendar's default");
  });

  testWidgets('a new event in a calendar switched off here says so, and can show it',
      (tester) async {
    await open(tester);
    await tester.runAsync(() => CalendarService.instance.setCalendarVisible('c', false));
    await tester.pumpAndSettle();

    final tuesday = find.widgetWithText(TextField, 'New event…').at(1);
    await tester.tap(tuesday);
    await tester.pump();
    await tester.enterText(tuesday, 'Run');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(cal.creates, hasLength(1));
    expect(find.text('Saved in "Cal", which is switched off on this device.'), findsOneWidget);

    await tester.tap(find.text('Show it'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Run'), findsWidgets);
    expect(find.textContaining('Dentist'), findsOneWidget);
  });

  testWidgets('a created event shows up right away', (tester) async {
    await open(tester);
    final tuesday = find.widgetWithText(TextField, 'New event…').at(1);
    await tester.tap(tuesday);
    await tester.pump();
    await tester.enterText(tuesday, 'Run');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(cal.creates, hasLength(1));
    expect(find.textContaining('Run'), findsWidgets);
  });

  testWidgets('phone: the line being edited stays above the keyboard', (tester) async {
    await open(tester, size: const Size(1080, 2340));
    await tester.tap(find.textContaining('Dentist'));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 420 * 2.625);
    await tester.pumpAndSettle();
    final r = tester.getRect(field('Dentist'));
    expect(r.top, greaterThanOrEqualTo(0));
    expect(r.bottom, lessThanOrEqualTo(2340 / 2.625 - 420));
    final editable = find.descendant(of: field('Dentist'), matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
  });
}
