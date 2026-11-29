import 'calendar_provider.dart';
import 'models.dart';

/// Fallback for platforms with no calendar backend: reads are empty, writes
/// throw a [CalendarException].
class UnsupportedCalendarProvider implements CalendarProvider {
  const UnsupportedCalendarProvider();

  static const _error =
      CalendarException('No calendar is connected yet. You can connect one in Settings, under Accounts.');

  @override
  bool get isAvailable => false;

  @override
  bool get canWriteAttendees => false;

  @override
  Future<bool> hasAccess() async => false;

  @override
  Future<bool> requestAccess() async => false;

  @override
  Future<List<CalendarInfo>> listCalendars() async => const [];

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      const [];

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
  }) async =>
      throw _error;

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
  }) async =>
      throw _error;

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async => event;

  @override
  Future<void> deleteEvent(CalendarEvent event) async => throw _error;
}
