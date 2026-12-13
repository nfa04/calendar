import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two calendars; remembers what was created, changed and deleted.
class _Calendar implements CalendarProvider {
  _Calendar(this.events);
  final List<CalendarEvent> events;
  final creates = <({String title, String? calendarId, String? description,
      EventExtras extras, List<Attendee> attendees})>[];
  final updates = <String>[];
  final deleted = <String>[];
  bool failDelete = false;

  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;
  @override
  Future<List<CalendarInfo>> listCalendars() async => const [
        CalendarInfo(id: 'a', name: 'A'),
        CalendarInfo(id: 'b', name: 'B'),
      ];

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
    creates.add((title: title, calendarId: calendarId, description: description,
        extras: extras, attendees: attendees));
    final id = 'new${creates.length}';
    events.add(CalendarEvent(
        id: id, calendarId: calendarId!, title: title, start: start, end: end));
    return id;
  }

  @override
  Future<void> updateEvent(CalendarEvent event,
      {String? title, DateTime? start, DateTime? end, bool? isAllDay,
      String? description, String? location, List<Attendee>? attendees,
      EventExtras? extras}) async {
    updates.add(event.id);
  }

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async => event.copyWith(
      extras: const EventExtras(
          reminders: [Duration(minutes: 10)], busy: false, url: 'https://x.org'));

  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    if (failDelete) throw const CalendarException('offline');
    deleted.add(event.id);
    events.removeWhere((e) => e.id == event.id);
  }

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final start = DateTime(2030, 1, 7, 9);
  late _Calendar cal;
  late CalendarEvent dentist;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dentist = CalendarEvent(
        id: 'd',
        calendarId: 'a',
        title: 'Dentist',
        description: 'Bring card',
        location: 'Main St',
        attendees: const [Attendee(email: 'anna@example.com', name: 'Anna')],
        start: start,
        end: start.add(const Duration(hours: 1)));
    cal = _Calendar([dentist]);
    CalendarService.instance = CalendarService(cal);
  });

  test('a changed calendar writes the event there and removes the old one',
      () async {
    await CalendarService.instance
        .updateEvent(dentist, title: 'Dentist 2', calendarId: 'b');
    expect(cal.updates, isEmpty, reason: 'not an in-place update');
    final c = cal.creates.single;
    expect(c.calendarId, 'b');
    expect(c.title, 'Dentist 2');
    expect(c.description, 'Bring card');
    expect(c.extras.reminders, [const Duration(minutes: 10)]);
    expect(c.extras.busy, false);
    expect(c.extras.url, 'https://x.org');
    expect(cal.deleted, ['d']);
    expect(cal.events.single.calendarId, 'b');
  });

  test('the same calendar, or none, is an ordinary update', () async {
    await CalendarService.instance.updateEvent(dentist, title: 'x', calendarId: 'a');
    await CalendarService.instance.updateEvent(dentist, title: 'y');
    expect(cal.updates, ['d', 'd']);
    expect(cal.creates, isEmpty);
    expect(cal.deleted, isEmpty);
  });

  test('an event with guests is not moved while invitations are on', () async {
    await CalendarService.instance.setSendInvites(true);
    await expectLater(
        CalendarService.instance.updateEvent(dentist, calendarId: 'b'),
        throwsA(isA<CalendarException>()));
    expect(cal.creates, isEmpty, reason: 'nothing half-done');
    expect(cal.deleted, isEmpty);
  });

  test('with invitations off the guests are only in the description', () async {
    await CalendarService.instance.updateEvent(dentist, calendarId: 'b');
    expect(cal.creates.single.attendees, isEmpty);
    expect(cal.deleted, ['d']);
  });

  test('a failed removal says the event is now in both', () async {
    cal.failDelete = true;
    await expectLater(
        CalendarService.instance.updateEvent(dentist, calendarId: 'b'),
        throwsA(isA<MoveIncompleteException>().having(
            (e) => e.message, 'message', contains('now in both'))));
    expect(cal.events.map((e) => e.calendarId), unorderedEquals(['a', 'b']));
  });
}
