import 'package:flutter/foundation.dart';

import 'caldav_provider.dart';
import 'calendar_provider.dart';
import 'models.dart';

/// Combines the device calendar with a CalDAV account. Ids that start with
/// `caldav:` belong to CalDAV; everything else to the device.
class CompositeCalendarProvider implements CalendarProvider {
  CompositeCalendarProvider({required this.device, required this.dav});

  final CalendarProvider device;
  final CalDavProvider dav;

  Iterable<CalendarProvider> get _active =>
      [device, dav].where((p) => p.isAvailable);

  CalendarProvider _for(String id) => CalDavProvider.owns(id) ? dav : device;

  @override
  bool get isAvailable => _active.isNotEmpty;

  @override
  bool get canWriteAttendees => _active.any((p) => p.canWriteAttendees);

  /// True when every backend in use is ready.
  @override
  Future<bool> hasAccess() async {
    for (final p in _active) {
      if (!await p.hasAccess()) return false;
    }
    return true;
  }

  @override
  Future<bool> requestAccess() async {
    var all = true;
    for (final p in _active) {
      if (!await p.hasAccess() && !await p.requestAccess()) all = false;
    }
    return all;
  }

  /// Runs [f] on each ready backend; one failing doesn't hide the others.
  Future<List<T>> _gather<T>(Future<List<T>> Function(CalendarProvider) f) async {
    final out = <T>[];
    for (final p in _active) {
      try {
        if (await p.hasAccess()) out.addAll(await f(p));
      } catch (e) {
        debugPrint('Calendar backend failed: $e');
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
  }) {
    final target = calendarId != null
        ? _for(calendarId)
        : device.isAvailable
            ? device
            : dav;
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
