import 'models.dart';

/// A source of calendars and events (device calendar, CalDAV, Google, ...).
///
/// Implement this to add a backend, then return it from
/// `createDefaultProvider()` in calendar_service.dart. Everything above this
/// layer (visibility settings, UI) only sees [CalendarInfo]/[CalendarEvent].
/// Optional capability of a backend: making a new, empty calendar in it.
abstract interface class CalendarCreator {
  /// Whether this backend can hold a new calendar right now.
  bool get canCreateCalendars;

  /// Creates a calendar and returns its id. [colorHex] is `#RRGGBB`.
  Future<String> createCalendar({required String name, String? colorHex});
}

abstract class CalendarProvider {
  /// Whether this backend can work on the current platform at all.
  bool get isAvailable;

  /// Whether read/write access is currently granted (no prompt).
  Future<bool> hasAccess();

  /// Asks the user for access (permission prompt, sign-in, ...).
  /// Returns whether access is now granted.
  Future<bool> requestAccess();

  Future<List<CalendarInfo>> listCalendars();

  /// Events overlapping [start, end) across all calendars.
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end);

  /// Whether [createEvent] can set a guest list on this platform.
  bool get canWriteAttendees;

  /// Creates an event, in [calendarId] or the backend's default calendar.
  /// Returns the new event's id.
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
  });

  /// Updates the given fields; null leaves a field unchanged. For
  /// [description] and [location] an empty string clears the field.
  /// [attendees] replaces the whole guest list (ignored where
  /// [canWriteAttendees] is false). [extras] fields that are null are left
  /// alone; a new repeat rule applies to the whole series.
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
  });

  /// [event] with everything known about it, [CalendarEvent.extras]
  /// included (lists of events may leave those out).
  Future<CalendarEvent> loadDetails(CalendarEvent event);

  Future<void> deleteEvent(CalendarEvent event);
}
