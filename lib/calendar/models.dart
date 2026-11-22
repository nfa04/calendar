import '../l10n.dart';

// App-level calendar models. These are deliberately independent of any
// plugin or backend so providers can be swapped without touching the UI.

class CalendarInfo {
  const CalendarInfo({
    required this.id,
    required this.name,
    this.colorHex,
    this.accountName,
    this.readOnly = false,
  });

  /// Opaque, provider-specific id. Stable for the lifetime of the calendar.
  final String id;
  final String name;
  final String? colorHex;

  /// Grouping label, e.g. the account the calendar belongs to.
  final String? accountName;
  final bool readOnly;
}

/// A person invited to an event.
class Attendee {
  const Attendee({required this.email, this.name});
  final String email;
  final String? name;

  @override
  bool operator ==(Object other) =>
      other is Attendee && other.email.toLowerCase() == email.toLowerCase();

  @override
  int get hashCode => email.toLowerCase().hashCode;
}

class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.calendarId,
    required this.title,
    required this.start,
    required this.end,
    this.isAllDay = false,
    this.description,
    this.location,
    this.attendees = const [],
  });

  /// Opaque, provider-specific id identifying this event (or occurrence of a
  /// recurring event) for [CalendarProvider.updateEvent] and `deleteEvent`.
  final String id;
  final String calendarId;
  final String title;

  /// Local times. For all-day events [end] is the midnight after the last day.
  final DateTime start, end;
  final bool isAllDay;
  final String? description, location;
  final List<Attendee> attendees;
}

/// Thrown by providers/services for failures a UI should show to the user
/// (no access, unsupported platform, ...).
class CalendarException implements Exception {
  const CalendarException(this._message, {this.offline = false});
  final String _message;

  /// The server could not be reached at all (no network, timeout). The
  /// request may work later, unlike a refusal from the server.
  final bool offline;

  /// Shown to people, so in their language.
  String get message => tr(_message);

  @override
  String toString() => message;
}
