import 'package:flutter/foundation.dart';

import 'caldav_provider.dart';
import 'calendar_provider.dart';
import 'google_calendar_provider.dart';
import 'models.dart';
import 'offline_calendar.dart';

/// Combines the device calendar with a CalDAV and a Google account. Ids that
/// start with `caldav:` belong to CalDAV, `google:` to Google; everything else
/// to the device.
class CompositeCalendarProvider implements CalendarProvider {
  CompositeCalendarProvider(
      {required this.device, required this.dav, required this.google});

  final CalendarProvider device;

  /// Usually wrapped in an [OfflineCalendar], so they keep working without
  /// a connection.
  final CalendarProvider dav, google;

  Iterable<CalendarProvider> get _active =>
      [device, dav, google].where((p) => p.isAvailable);

  CalendarProvider _for(String id) => CalDavProvider.owns(id)
      ? dav
      : GoogleCalendarProvider.owns(id)
          ? google
          : device;

  @override
  bool get isAvailable => _active.isNotEmpty;

  @override
  bool get canWriteAttendees => _active.any((p) => p.canWriteAttendees);

  /// True when at least one backend is ready, so declining the device
  /// calendar doesn't lock out a Google or CalDAV account.
  @override
  Future<bool> hasAccess() async {
    for (final p in _active) {
      if (await p.hasAccess()) return true;
    }
    return false;
  }

  @override
  Future<bool> requestAccess() async {
    var any = false;
    for (final p in _active) {
      if (await p.hasAccess() || await p.requestAccess()) any = true;
    }
    return any;
  }

  /// Runs [f] on each ready backend; one failing doesn't hide the others.
  /// Why the last read from a backend failed, or null when all succeeded.
  String? lastError;

  Future<List<T>> _gather<T>(Future<List<T>> Function(CalendarProvider) f) async {
    final out = <T>[];
    lastError = null;
    for (final p in _active) {
      try {
        if (await p.hasAccess()) out.addAll(await f(p));
        // Saved events were shown because the server failed: say why.
        if (p is OfflineCalendar && p.warning != null) lastError = p.warning;
      } catch (e) {
        debugPrint('Calendar backend failed: $e');
        lastError = e is CalendarException ? e.message : '$e';
      }
    }
    return out;
  }

  @override
  Future<List<CalendarInfo>> listCalendars() =>
      _gather((p) => p.listCalendars());

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) =>
      _gather((p) => p.listEvents(start, end));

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
  }) async {
    CalendarProvider? target = calendarId != null ? _for(calendarId) : null;
    if (target == null) {
      // A signed-in account beats the device calendar, so new events reach
      // Google/CalDAV unless a default calendar says otherwise.
      for (final p in [google, dav, device].where((p) => p.isAvailable)) {
        if (await p.hasAccess()) {
          target = p;
          break;
        }
      }
    }
    target ??= _active.first;
    return target.createEvent(
      title: title,
      start: start,
      end: end,
      isAllDay: isAllDay,
      description: description,
      location: location,
      // A calendar of the other backend can't be used here.
      calendarId: calendarId != null && identical(_for(calendarId), target)
          ? calendarId
          : null,
      attendees: attendees,
    );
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
  }) =>
      _for(event.calendarId).updateEvent(event,
          title: title,
          start: start,
          end: end,
          isAllDay: isAllDay,
          description: description,
          location: location,
          attendees: attendees);

  @override
  Future<void> deleteEvent(CalendarEvent event) =>
      _for(event.calendarId).deleteEvent(event);
}
