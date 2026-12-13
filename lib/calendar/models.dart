import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../l10n.dart';

/// Tells whoever listens that an account's sign-in changed (it was refused,
/// renewed or removed), so the notice shows or goes at once, wherever the
/// change was found.
class AuthSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}

// App-level calendar models. These are deliberately independent of any
// plugin or backend so providers can be swapped without touching the UI.

/// A place a new calendar can be created: the device or one account.
class CalendarTarget {
  const CalendarTarget(this.id, this.label);
  final String id, label;

  static const device = 'device';
}

class CalendarInfo {
  const CalendarInfo({
    required this.id,
    required this.name,
    this.colorHex,
    this.accountName,
    this.readOnly = false,
    this.defaultReminders,
  });

  /// Opaque, provider-specific id. Stable for the lifetime of the calendar.
  final String id;
  final String name;
  final String? colorHex;

  /// Grouping label, e.g. the account the calendar belongs to.
  final String? accountName;
  final bool readOnly;

  /// The reminders of events that use the calendar's default ones (their
  /// [EventExtras.reminders] is null), where the backend has such defaults
  /// (Google); null when not known.
  final List<Duration>? defaultReminders;

  /// [colorHex] (`#RRGGBB` or `#AARRGGBB`) as a colour, if it parses.
  Color? get color {
    final h = colorHex?.replaceFirst('#', '');
    final v = h == null ? null : int.tryParse(h, radix: 16);
    if (v == null) return null;
    return Color(h!.length <= 6 ? 0xFF000000 | v : v);
  }
}

/// A person invited to an event.
class Attendee {
  const Attendee({required this.email, this.name});
  final String email;
  final String? name;

  /// A person without an email address (e.g. a contact that has none). They
  /// can't be invited, so they are only noted in the event's description.
  bool get isNameOnly => email.isEmpty;

  String get _key => isNameOnly ? 'name:${(name ?? '').toLowerCase()}' : email.toLowerCase();

  @override
  bool operator ==(Object other) => other is Attendee && other._key == _key;

  @override
  int get hashCode => _key.hashCode;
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
    this.extras = const EventExtras(),
    this.recurring = false,
    this.canChangeRepeat = true,
    this.canChangeOccurrence = true,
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

  /// Reminders, repeat, busy/free and link, as far as they are known. Lists
  /// of events may leave them out; [CalendarProvider.loadDetails] fills them.
  final EventExtras extras;

  /// One occurrence of a repeating event (even when its rule is not known).
  final bool recurring;

  /// Whether the backend can change how this event repeats.
  final bool canChangeRepeat;

  /// Whether this occurrence can be moved or deleted on its own (CalDAV
  /// repeating events can't: the change would hit every occurrence).
  final bool canChangeOccurrence;

  CalendarEvent copyWith({
    String? id,
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
    bool? recurring,
    bool? canChangeRepeat,
    bool? canChangeOccurrence,
  }) => CalendarEvent(
    id: id ?? this.id,
    calendarId: calendarId,
    title: title ?? this.title,
    start: start ?? this.start,
    end: end ?? this.end,
    isAllDay: isAllDay ?? this.isAllDay,
    description: description ?? this.description,
    location: location ?? this.location,
    attendees: attendees ?? this.attendees,
    extras: extras ?? this.extras,
    recurring: recurring ?? this.recurring,
    canChangeRepeat: canChangeRepeat ?? this.canChangeRepeat,
    canChangeOccurrence: canChangeOccurrence ?? this.canChangeOccurrence,
  );
}

/// How often an event repeats, as offered in the app. Rules the app does not
/// offer (every second week, weekdays only, ...) are kept as they are.
enum Repeat {
  daily('DAILY'),
  weekly('WEEKLY'),
  monthly('MONTHLY'),
  yearly('YEARLY');

  const Repeat(this.freq);
  final String freq;

  /// The iCalendar rule (without "RRULE:").
  String get rule => 'FREQ=$freq';

  /// The plain repeat [rule] is, or null for a rule with more to it.
  static Repeat? of(String rule) {
    final parts = rule.toUpperCase().split(';').where((p) => p.isNotEmpty).toList();
    // An end (COUNT/UNTIL) or the default interval keeps it plain enough to
    // show; anything else is a custom rule.
    final rest = parts.where((p) =>
        !p.startsWith('FREQ=') && p != 'INTERVAL=1' && !p.startsWith('WKST='));
    if (rest.isNotEmpty) return null;
    for (final r in values) {
      if (parts.contains('FREQ=${r.freq}')) return r;
    }
    return null;
  }
}

/// The details beyond title, time, place and people. In an event, null
/// means "not known" (or the calendar's default reminders); in a change,
/// null means "leave as it is".
class EventExtras {
  const EventExtras(
      {this.reminders, this.repeat, this.busy, this.url, this.newId});

  /// How long before the start to remind; empty = no reminders.
  final List<Duration>? reminders;

  /// iCalendar recurrence rule without "RRULE:", e.g. `FREQ=WEEKLY`.
  /// In a change, an empty string stops the event repeating.
  final String? repeat;

  /// Shown as busy (blocks the time) or free.
  final bool? busy;

  /// A web link. In a change, an empty string removes it.
  final String? url;

  /// For a create only: an id chosen on the device for the new event, so a
  /// create that is sent twice (its first answer was lost) still makes one
  /// event. Google: 5-1024 chars of [a-v0-9] (base32hex). CalDAV: the UID.
  /// Ignored by [isEmpty]; [over] keeps the base's; providers that can't use it ignore it.
  final String? newId;

  bool get isEmpty =>
      reminders == null && repeat == null && busy == null && url == null;

  /// These changes made to [base].
  EventExtras over(EventExtras base) => EventExtras(
    reminders: reminders ?? base.reminders,
    repeat: repeat == null ? base.repeat : (repeat!.isEmpty ? null : repeat),
    busy: busy ?? base.busy,
    url: url == null ? base.url : (url!.isEmpty ? null : url),
    newId: base.newId ?? newId,
  );

  Map<String, Object?> toJson() => {
    if (reminders != null) 'r': [for (final d in reminders!) d.inMinutes],
    'rr': ?repeat,
    'b': ?busy,
    'u': ?url,
    'id': ?newId,
  };

  static EventExtras fromJson(Map<String, dynamic>? m) => m == null
      ? const EventExtras()
      : EventExtras(
          reminders: m['r'] == null
              ? null
              : [for (final n in m['r'] as List) Duration(minutes: (n as num).toInt())],
          repeat: m['rr'] as String?,
          busy: m['b'] as bool?,
          url: m['u'] as String?,
          newId: m['id'] as String?,
        );
}

/// Thrown by providers/services for failures a UI should show to the user
/// (no access, unsupported platform, ...).
/// A move whose copy was made but whose old event could not be removed: the
/// event is now in both calendars, so trying the same edit again would make
/// a third.
class MoveIncompleteException extends CalendarException {
  const MoveIncompleteException(super.message);
}

class CalendarException implements Exception {
  const CalendarException(this._message,
      {this.offline = false, this.noConnection = false});
  final String _message;

  /// The request may work later (no network, timeout, server busy), unlike
  /// a refusal from the server. Changes are queued instead of failing.
  final bool offline;

  /// The device has no connection at all. Nothing worth reporting: saved
  /// events are shown quietly. Any other failure, even one that may pass
  /// (a timeout, Google busy), is said, so a calendar never just stops
  /// updating without a word.
  final bool noConnection;

  /// Shown to people, so in their language.
  String get message => tr(_message);

  @override
  String toString() => message;
}

/// A read where some calendars answered and others failed: [events] are
/// those that did answer; for [failedCalendars] the saved copy is the best
/// there is.
class PartialReadException extends CalendarException {
  const PartialReadException(
    super.message, {
    required this.events,
    required this.failedCalendars,
    super.offline,
    super.noConnection,
  });

  final List<CalendarEvent> events;
  final Set<String> failedCalendars;
}
