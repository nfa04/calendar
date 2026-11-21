import 'package:device_calendar_plus/device_calendar_plus.dart' as plugin;
import 'package:flutter/foundation.dart';

import 'calendar_provider.dart';
import 'models.dart';

/// The Android/iOS system calendar, via `device_calendar_plus`.
/// This is the only file that knows about that plugin.
class DeviceCalendarProvider implements CalendarProvider {
  DeviceCalendarProvider();

  plugin.DeviceCalendar get _plugin => plugin.DeviceCalendar.instance;

  @override
  bool get isAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  // The guest list is writable on Android only; EventKit's is read-only.
  @override
  bool get canWriteAttendees =>
      isAvailable && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> hasAccess() async =>
      isAvailable &&
      await _plugin.hasPermissions() == plugin.CalendarPermissionStatus.granted;

  @override
  Future<bool> requestAccess() async =>
      isAvailable &&
      await _plugin.requestPermissions() ==
          plugin.CalendarPermissionStatus.granted;

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    final calendars = await _plugin.listCalendars();
    return [
      for (final c in calendars)
        if (!c.hidden)
          CalendarInfo(
            id: c.id,
            name: c.name,
            colorHex: c.colorHex,
            accountName: c.accountName,
            readOnly: c.readOnly,
          ),
    ];
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    final events = await _plugin.listEvents(start, end);
    return [
      for (final e in events)
        CalendarEvent(
          id: e.instanceId,
          calendarId: e.calendarId,
          title: e.title,
          start: e.startDate,
          end: e.endDate,
          isAllDay: e.isAllDay,
          description: e.description,
          location: e.location,
        ),
    ];
  }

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
  }) =>
      _plugin.createEvent(
        calendarId: calendarId,
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        android: canWriteAttendees && attendees.isNotEmpty
            ? plugin.EventOptionsAndroid(attendees: [
                for (final a in attendees)
                  plugin.AttendeeWriteAndroid(email: a.email, name: a.name),
              ])
            : null,
      );

  @override
  Future<void> updateEvent(
    CalendarEvent event, {
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
  }) =>
      _plugin.updateEvent(
        instanceId: event.id,
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: isAllDay,
      );

  @override
  Future<void> deleteEvent(CalendarEvent event) =>
      _plugin.deleteEvent(instanceId: event.id);
}
