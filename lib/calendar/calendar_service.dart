import 'package:shared_preferences/shared_preferences.dart';

import 'caldav_provider.dart';
import 'calendar_provider.dart';
import 'composite_calendar_provider.dart';
import 'device_calendar_provider.dart';
import 'google_calendar_provider.dart';
import 'models.dart';
import 'offline_calendar.dart';
import 'unsupported_calendar_provider.dart';
import '../l10n.dart';

export 'models.dart';

/// The one place that decides which backend the app uses. To switch to
/// another backend (CalDAV, Google, a macOS EventKit bridge, ...), return it
/// here, e.g. per platform.
CalendarProvider createDefaultProvider() {
  final CalendarProvider device = DeviceCalendarProvider().isAvailable
      ? DeviceCalendarProvider()
      : const UnsupportedCalendarProvider();
  final dav = CalDavProvider.instance, google = GoogleCalendarProvider.instance;
  // The device calendar works offline by itself; the online accounts get a
  // copy of their events on the device and an outbox for changes.
  return CompositeCalendarProvider(
    device: device,
    dav: OfflineCalendar(dav,
        source: 'caldav',
        idPrefix: CalDavProvider.idPrefix,
        account: () => dav.config == null
            ? null
            : '${dav.config!.url}|${dav.config!.username}'),
    google: OfflineCalendar(google,
        source: 'google',
        idPrefix: GoogleCalendarProvider.idPrefix,
        // The email survives an expired browser token; only signing out
        // clears it.
        account: () => google.email ?? (google.signedIn ? '?' : null)),
  );
}

/// App-level calendar logic on top of a [CalendarProvider]: access handling
/// and the user's calendar visibility choices. The UI talks only to this.
class CalendarService {
  CalendarService(this._provider);

  // Not final so tests can swap in a fake backend.
  static CalendarService instance = CalendarService(createDefaultProvider());

  final CalendarProvider _provider;

  static const _hiddenKey = 'hidden_calendar_ids';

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
  }

  static const _defaultKey = 'default_calendar_id';

  /// Calendar that new events go to, or null for the backend's default.
  Future<String?> defaultCalendarId() async =>
      (await SharedPreferences.getInstance()).getString(_defaultKey);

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

  /// Events overlapping [start, end) from the calendars the user has enabled.
  /// Empty without access.
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    if (!_provider.isAvailable) return const [];
    await _loadSettings();
    final events = await _provider.listEvents(start, end);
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
  }) async {
    await _requireAccess();
    calendarId ??= await defaultCalendarId();
    // Backends that can't store a guest list (iOS) get the people noted in
    // the description instead.
    final canInvite = _provider.canWriteAttendees;
    if (!canInvite && attendees.isNotEmpty) {
      final names = attendees.map((a) => a.name ?? a.email).join(', ');
      description = [
        if (description != null && description.isNotEmpty) description,
        tr('With: {names}', {'names': names}),
      ].join('\n');
    }
    return _provider.createEvent(
      title: title,
      start: start,
      end: end,
      isAllDay: isAllDay,
      description: description,
      location: location,
      calendarId: calendarId,
      attendees: canInvite ? attendees : const [],
    );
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
  }) async {
    await _requireAccess();
    await _provider.updateEvent(event,
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        attendees: attendees);
  }

  Future<void> deleteEvent(CalendarEvent event) async {
    await _requireAccess();
    await _provider.deleteEvent(event);
  }

  Future<void> _requireAccess() async {
    if (!isAvailable) {
      throw const CalendarException(
          'No calendar is available on this platform.');
    }
    if (!await ensureAccess(prompt: true)) {
      throw const CalendarException('Calendar access was not granted.');
    }
  }
}
