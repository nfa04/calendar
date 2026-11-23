import 'package:device_calendar_plus/device_calendar_plus.dart' as plugin;
import 'package:flutter/foundation.dart';

import 'calendar_provider.dart';
import 'models.dart';

/// The Android/iOS system calendar, via `device_calendar_plus`.
/// This is the only file that knows about that plugin.
class DeviceCalendarProvider implements CalendarProvider, CalendarCreator {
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
  bool get canCreateCalendars => isAvailable;

  @override
  Future<String> createCalendar({required String name, String? colorHex}) async {
    try {
      return await _plugin.createCalendar(name: name, colorHex: colorHex);
    } catch (e) {
      throw CalendarException('Could not create the calendar: $e');
    }
  }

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
          attendees: [
            for (final a in e.attendees ?? const <plugin.Attendee>[])
              if ((a.emailAddress ?? '').isNotEmpty)
                Attendee(email: a.emailAddress!, name: a.name),
          ],
          extras: EventExtras(
            reminders: e.reminders,
            repeat: _rule(e.recurrenceRule?.rruleString),
            busy: switch (e.availability) {
              plugin.EventAvailability.free => false,
              plugin.EventAvailability.notSupported => null,
              _ => true,
            },
            url: e.url,
          ),
          recurring: e.isRecurring,
          // The system calendar sets a repeat only when creating an event.
          canChangeRepeat: false,
        ),
    ];
  }

  /// The rule without an "RRULE:" prefix, if the platform added one.
  static String? _rule(String? r) =>
      r?.replaceFirst(RegExp('^RRULE:', caseSensitive: false), '');

  // Everything is already in the listed events.
  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async => event;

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
  }) =>
      _plugin.createEvent(
        calendarId: calendarId,
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        url: extras.url,
        availability: extras.busy == false
            ? plugin.EventAvailability.free
            : plugin.EventAvailability.busy,
        recurrenceRule: extras.repeat == null
            ? null
            : plugin.RecurrenceRule.fromRruleString(extras.repeat!),
        reminders: extras.reminders,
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
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
  }) async {
    if (extras?.repeat != null) {
      throw const CalendarException(
          "This calendar can't change how an existing event repeats.");
    }
    final reminders = extras?.reminders;
    await _plugin.updateEvent(
        instanceId: event.id,
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: isAllDay,
        description: _patch(description),
        location: _patch(location),
        url: _patch(extras?.url),
        availability: switch (extras?.busy) {
          null => null,
          true => plugin.EventAvailability.busy,
          false => plugin.EventAvailability.free,
        },
        reminders: reminders == null
            ? null
            : reminders.isEmpty
                ? const plugin.Patch.clear()
                : plugin.Patch.set(reminders),
        android: canWriteAttendees && attendees != null
            ? plugin.EventUpdateOptionsAndroid(
                attendees: attendees.isEmpty
                    ? const plugin.Patch.clear()
                    : plugin.Patch.set([
                        for (final a in attendees)
                          plugin.AttendeeWriteAndroid(
                              email: a.email, name: a.name),
                      ]))
            : null,
      );
  }

  /// null = leave alone, empty = clear, otherwise set.
  static plugin.Patch<String>? _patch(String? v) => v == null
      ? null
      : v.isEmpty
          ? const plugin.Patch.clear()
          : plugin.Patch.set(v);

  @override
  Future<void> deleteEvent(CalendarEvent event) =>
      _plugin.deleteEvent(instanceId: event.id);
}
