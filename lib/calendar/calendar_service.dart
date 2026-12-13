import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:shared_preferences/shared_preferences.dart';

import 'accounts.dart';
import 'calendar_provider.dart';
import 'composite_calendar_provider.dart';
import 'device_calendar_provider.dart';
import 'models.dart';
import 'offline_calendar.dart';
import 'unsupported_calendar_provider.dart';
import '../l10n.dart';

export 'accounts.dart' show AccountKind;
export 'models.dart';

/// The one place that decides which backend the app uses. To switch to
/// another backend (CalDAV, Google, a macOS EventKit bridge, ...), return it
/// here, e.g. per platform.
CalendarProvider createDefaultProvider() {
  final CalendarProvider device = DeviceCalendarProvider().isAvailable
      ? DeviceCalendarProvider()
      : const UnsupportedCalendarProvider();
  // The device calendar works offline by itself; the online accounts get a
  // copy of their events on the device and an outbox for changes.
  return CompositeCalendarProvider(
      device: device, accounts: CalendarAccounts.instance);
}

/// App-level calendar logic on top of a [CalendarProvider]: access handling
/// and the user's calendar visibility choices. The UI talks only to this.
class CalendarService {
  CalendarService(this._provider);

  // Not final so tests can swap in a fake backend.
  static CalendarService instance = CalendarService(createDefaultProvider());

  final CalendarProvider _provider;

  static const _hiddenKey = 'hidden_calendar_ids';

  /// Called after an event was created, changed or deleted here, or a
  /// calendar shown or hidden (the reminder notifications listen).
  static VoidCallback? onEventsChanged;

  /// The accounts this service reads (the app's one set, unless a test
  /// gave it others).
  CalendarAccounts get accounts {
    final p = _provider;
    return p is CompositeCalendarProvider ? p.accounts : CalendarAccounts.instance;
  }

  /// Whether an account must sign in again (its saved events still show,
  /// and changes wait for it).
  bool get needsSignIn => accounts.slots.any((a) => a.needsSignIn);

  /// The accounts that must sign in again.
  List<CalendarAccount> get signedOutAccounts =>
      accounts.slots.where((a) => a.needsSignIn).toList();

  /// Whether a calendar backend works on this platform.
  bool get isAvailable => _provider.isAvailable;

  /// Whether events get a real guest list here (Android only). Elsewhere the
  /// people are written into the event's notes instead.
  bool get canWriteAttendees => _provider.canWriteAttendees;

  // --- Visibility settings -------------------------------------------------

  /// Calendars the user has switched off. Stored as a deny-list so calendars
  /// added later show up by default.
  Set<String> _hidden = {};
  bool _settingsLoaded = false;

  Future<void> _loadSettings() async {
    if (_settingsLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    _hidden = (prefs.getStringList(_hiddenKey) ?? const []).toSet();
    _settingsLoaded = true;
    OfflineCalendar.isHidden = _hidden.contains;
  }

  static const _defaultKey = 'default_calendar_id';

  /// Calendar that new events go to, or null for the backend's default.
  Future<String?> defaultCalendarId() async =>
      (await SharedPreferences.getInstance()).getString(_defaultKey);

  static const _inviteKey = 'send_invites';

  /// Whether guests are really invited (the backend emails them). Off by
  /// default: guests are then only noted in the event description.
  Future<bool> sendInvites() async =>
      (await SharedPreferences.getInstance()).getBool(_inviteKey) ?? false;

  Future<void> setSendInvites(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(_inviteKey, v);

  Future<void> setDefaultCalendarId(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    id == null ? await prefs.remove(_defaultKey) : await prefs.setString(_defaultKey, id);
  }

  Future<bool> isCalendarVisible(String calendarId) async {
    await _loadSettings();
    return !_hidden.contains(calendarId);
  }

  Future<void> setCalendarVisible(String calendarId, bool visible) async {
    await _loadSettings();
    visible ? _hidden.remove(calendarId) : _hidden.add(calendarId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenKey, _hidden.toList());
    onEventsChanged?.call();
  }

  // --- Access ----------------------------------------------------------------

  Future<bool> hasAccess() => _provider.hasAccess();

  /// Checks access, prompting the user if [prompt] is true and it's not yet
  /// granted. Returns whether access is granted.
  Future<bool> ensureAccess({bool prompt = false}) async {
    if (!isAvailable) return false;
    if (await _provider.hasAccess()) return true;
    return prompt && await _provider.requestAccess();
  }

  // --- Reading ---------------------------------------------------------------

  /// Why a backend (Google, CalDAV) failed on the last read, if it did.
  String? get lastError {
    final p = _provider;
    return p is CompositeCalendarProvider ? p.lastError : null;
  }

  /// All calendars (empty without access). Used by settings.
  Future<List<CalendarInfo>> listCalendars() async {
    if (!_provider.isAvailable) return const [];
    return _provider.listCalendars();
  }

  Map<String, Color?> _colors = const {};
  Map<String, String> _names = const {};

  /// Colour of each calendar, kept from the last [listEvents] so the UI can
  /// look it up synchronously.
  Future<void> _refreshCalendarColors() async {
    try {
      final all = await _provider.listCalendars();
      _colors = {for (final c in all) c.id: c.color};
      _names = {for (final c in all) c.id: c.name};
    } catch (_) {
      // Keep the previous colours; the chip is only decoration.
    }
  }

  /// The colour of [calendarId], or null when it is unknown or the user only
  /// has one calendar (a chip would then say nothing).
  Color? calendarColor(String calendarId) =>
      _colors.length > 1 ? _colors[calendarId] : null;

  /// Places the user can add a calendar to: the device and each account.
  List<CalendarTarget> get creatableTargets {
    final p = _provider;
    return p is CompositeCalendarProvider ? p.creatableTargets : const [];
  }

  /// Whether the device has a calendar of its own to offer.
  bool get deviceAvailable {
    final p = _provider;
    return p is CompositeCalendarProvider && p.deviceAvailable;
  }

  /// Account kinds with no account yet (to point the user to setting one up).
  List<AccountKind> get kindsWithoutAccount {
    final p = _provider;
    return p is CompositeCalendarProvider ? p.kindsWithoutAccount : const [];
  }

  /// Makes a new empty calendar in [target] (a [CalendarTarget.id]) and
  /// returns its id.
  Future<String> createCalendar(
      {required String name,
      String? colorHex,
      required String target}) async {
    final p = _provider;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const CalendarException('Give the calendar a name.');
    }
    if (p is! CompositeCalendarProvider) {
      throw const CalendarException('No calendar is connected yet. You can connect one in Settings, under Accounts.');
    }
    return p.createCalendar(name: trimmed, colorHex: colorHex, target: target);
  }

  /// Events overlapping [start, end) from the calendars the user has enabled.
  /// Empty without access.
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      (await readEvents(start, end)).events;

  /// [listEvents] with why an account failed in this very read, if one did
  /// (saved events then stand in for its).
  Future<({List<CalendarEvent> events, String? problem})> readEvents(
      DateTime start, DateTime end) async {
    if (!_provider.isAvailable) return (events: <CalendarEvent>[], problem: null);
    await _loadSettings();
    // The colours are fetched alongside, not after, the events.
    final colors = _refreshCalendarColors();
    final p = _provider;
    final List<CalendarEvent> events;
    String? problem;
    if (p is CompositeCalendarProvider) {
      final r = await p.readEvents(start, end);
      events = r.events;
      problem = r.problem;
    } else {
      events = await p.listEvents(start, end);
    }
    await colors;
    // Kept across reads (the reminders read other ranges meanwhile).
    for (final e in events) {
      if (_hidden.contains(e.calendarId)) _leftOut[e.id] = e.calendarId;
    }
    if (_leftOut.length > 500) _leftOut.clear();
    return (
      events: events.where((e) => !_hidden.contains(e.calendarId)).toList(),
      problem: problem,
    );
  }

  /// Events left out of reads because their calendar is switched off:
  /// event id -> calendar id.
  final Map<String, String> _leftOut = {};

  /// The switched-off calendar the new event [eventId] went to, if it did,
  /// so it doesn't just vanish. [calendarId] is the one it was saved to,
  /// when known.
  Future<String?> hiddenCalendarOf(String eventId, {String? calendarId}) async {
    await _loadSettings();
    final cal = calendarId ?? await defaultCalendarId();
    if (cal != null) return _hidden.contains(cal) ? cal : null;
    // The account chose: as the last reads found it (a repeating event's
    // occurrences have the series' id and a suffix).
    for (final MapEntry(:key, :value) in _leftOut.entries) {
      if (key == eventId || key.startsWith('${eventId}_')) {
        return _hidden.contains(value) ? value : null;
      }
    }
    return null;
  }

  /// The name of [calendarId], as of the last read.
  String? calendarName(String calendarId) => _names[calendarId];

  /// The events of [listEvents] as last saved on the device, without
  /// waiting for the online accounts; null where nothing is saved (backends
  /// without a device copy). Shown while [listEvents] is on its way.
  Future<List<CalendarEvent>?> savedEvents(DateTime start, DateTime end) async {
    final p = _provider;
    if (!p.isAvailable || p is! CompositeCalendarProvider) return null;
    await _loadSettings();
    final events = await p.savedEvents(start, end);
    return events.where((e) => !_hidden.contains(e.calendarId)).toList();
  }

  // --- Writing ---------------------------------------------------------------
  // Write methods throw [CalendarException] when the backend is unavailable
  // or access is denied, so callers can show a message.

  /// Creates an event and returns its id. For all-day events pass midnight
  /// dates with [end] the midnight after the last day (a one-day event on the
  /// 5th is 5th 00:00 to 6th 00:00).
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
    await _requireAccess();
    calendarId ??= await defaultCalendarId();
    // Guests are noted in the description unless invites are switched on in
    // settings and the backend can store a guest list. People without an
    // email can't be invited anywhere, so they are always only noted.
    final canInvite = _provider.canWriteAttendees && await sendInvites();
    final noted = [
      for (final a in attendees)
        if (!canInvite || a.isNameOnly) a,
    ];
    if (noted.isNotEmpty) {
      final names = noted.map((a) => a.name ?? a.email).join(', ');
      description = [
        if (description != null && description.isNotEmpty) description,
        tr('With: {names}', {'names': names}),
      ].join('\n');
    }
    final id = await _provider.createEvent(
      title: title,
      start: start,
      end: end,
      isAllDay: isAllDay,
      description: description,
      location: location,
      calendarId: calendarId,
      attendees: canInvite
          ? [for (final a in attendees) if (!a.isNameOnly) a]
          : const [],
      extras: extras,
    );
    onEventsChanged?.call();
    return id;
  }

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
    String? calendarId,
  }) async {
    await _requireAccess();
    if (calendarId != null && calendarId != event.calendarId) {
      return _move(event, calendarId,
          title: title,
          start: start,
          end: end,
          isAllDay: isAllDay,
          description: description,
          location: location,
          attendees: attendees,
          extras: extras);
    }
    // With invites off, guests are never written to the event.
    if (!await sendInvites()) attendees = null;
    await _provider.updateEvent(event,
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        attendees: attendees?.where((a) => !a.isNameOnly).toList(),
        extras: extras);
    onEventsChanged?.call();
  }

  /// Moves [event] to [calendarId] (with the given changes applied): no
  /// backend can do that in place, so it is written to the new calendar and
  /// then removed from the old one. A failure to remove the old one leaves a
  /// copy in both, and says so.
  Future<void> _move(
    CalendarEvent event,
    String calendarId, {
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
  }) async {
    final full = await loadDetails(event);
    final canInvite = _provider.canWriteAttendees && await sendInvites();
    // Writing the copy would invite the guests anew and removing the
    // original would cancel it for them.
    final invited = attendees ?? full.attendees;
    if (canInvite && invited.any((a) => !a.isNameOnly)) {
      throw CalendarException(
          'This event has guests, and moving it would send them a new invitation. Switch invitations off in Settings to move it anyway.');
    }
    await createEvent(
      title: title ?? full.title,
      start: start ?? full.start,
      end: end ?? full.end,
      isAllDay: isAllDay ?? full.isAllDay,
      description: description ?? full.description,
      location: location ?? full.location,
      calendarId: calendarId,
      // Guests who are only named are already in the description.
      attendees: attendees ?? const [],
      extras: (extras ?? const EventExtras()).over(EventExtras(
        reminders: full.extras.reminders,
        repeat: full.extras.repeat,
        busy: full.extras.busy,
        url: full.extras.url,
      )),
    );
    try {
      await _provider.deleteEvent(event);
    } catch (e) {
      throw MoveIncompleteException(tr(
          'The event was copied to the other calendar, but could not be removed from the old one (it is now in both): {error}',
          {'error': e}));
    } finally {
      onEventsChanged?.call();
    }
  }

  /// [event] with its reminders, repeat rule and link. Throws when they
  /// can't be read (offline, say): the caller must not show [event]'s own
  /// "no repeat, no reminders" as if it were so.
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    try {
      return await _provider.loadDetails(event);
    } catch (e) {
      debugPrint('Event details not loaded: $e');
      rethrow;
    }
  }

  Future<void> deleteEvent(CalendarEvent event) async {
    await _requireAccess();
    await _provider.deleteEvent(event);
    onEventsChanged?.call();
  }

  Future<void> _requireAccess() async {
    if (!isAvailable) {
      throw const CalendarException(
          'No calendar is connected yet. You can connect one in Settings, under Accounts.');
    }
    if (!await ensureAccess(prompt: true)) {
      throw const CalendarException('Calendar access was not granted.');
    }
  }
}
