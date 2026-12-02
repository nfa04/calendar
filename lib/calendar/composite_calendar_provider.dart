import 'dart:async';

import 'package:flutter/foundation.dart';

import '../l10n.dart';
import 'accounts.dart';
import 'calendar_provider.dart';
import 'models.dart';
import 'offline_calendar.dart';

/// Combines the device calendar with any number of CalDAV and Google
/// accounts. An id starting with an account's prefix (`caldav:`, `google:`,
/// `caldav-<id>:` …) belongs to that account; everything else to the device.
class CompositeCalendarProvider implements CalendarProvider, CalendarCreator {
  CompositeCalendarProvider({required this.device, required this.accounts});

  final CalendarProvider device;

  /// Their providers are wrapped in an [OfflineCalendar], so they keep
  /// working without a connection.
  final CalendarAccounts accounts;

  Iterable<CalendarProvider> get _active => [
        device,
        for (final a in accounts.slots) a.provider,
      ].where((p) => p.isAvailable || _signedOut(p));

  /// Whether [p] is an account that must sign in again. It stays part of
  /// the calendar: its saved events show and new events for it are kept
  /// to be sent after she signs in, rather than going to another account.
  bool _signedOut(CalendarProvider p) =>
      accounts.slots.any((a) => a.needsSignIn && identical(a.provider, p));

  CalendarProvider _for(String id) {
    final a = accounts.owner(id);
    if (a != null) return a.provider;
    if (RegExp(r'^(caldav|google)(-\w+)?:').hasMatch(id)) {
      throw const CalendarException('The account of this calendar was removed.');
    }
    return device;
  }

  /// Whether this device has a calendar of its own to read (phones and
  /// tablets; the accounts are separate).
  bool get deviceAvailable => device.isAvailable;

  /// Places a new calendar can be created right now.
  List<CalendarTarget> get creatableTargets => [
        if (device.isAvailable &&
            device is CalendarCreator &&
            (device as CalendarCreator).canCreateCalendars)
          CalendarTarget(CalendarTarget.device, tr('This device')),
        for (final a in accounts.set)
          if (a.provider.canCreateCalendars) CalendarTarget(a.key, a.title),
      ];

  /// Account kinds that have no account yet, so the user can be pointed to
  /// setting one up. Google is left out in builds that cannot sign in.
  List<AccountKind> get kindsWithoutAccount => [
        if (!accounts.set.any((a) => a.kind == AccountKind.caldav)) AccountKind.caldav,
        if (!accounts.set.any((a) => a.kind == AccountKind.google) &&
            accounts.slots.any((a) => a.google?.supported ?? false))
          AccountKind.google,
      ];

  @override
  bool get canCreateCalendars => creatableTargets.isNotEmpty;

  /// Creates a calendar in [target] (a [CalendarTarget.id]), or the first
  /// place that can when null.
  @override
  Future<String> createCalendar(
      {required String name, String? colorHex, String? target}) {
    final id = target ??
        creatableTargets.firstOrNull?.id ??
        (throw const CalendarException('No calendar account can create calendars.'));
    final CalendarProvider p;
    if (id == CalendarTarget.device) {
      p = device;
    } else {
      final a = accounts.set.where((a) => a.key == id).firstOrNull;
      if (a == null) {
        throw const CalendarException('This calendar account is not set up.');
      }
      p = a.provider;
    }
    if (p is! CalendarCreator || !p.isAvailable) {
      throw const CalendarException('This calendar account is not set up.');
    }
    return (p as CalendarCreator).createCalendar(name: name, colorHex: colorHex);
  }

  @override
  bool get isAvailable => _active.isNotEmpty;

  @override
  bool get canWriteAttendees => _active.any((p) => p.canWriteAttendees);

  /// True when at least one backend is ready, so declining the device
  /// calendar doesn't lock out a Google or CalDAV account.
  @override
  Future<bool> hasAccess() async {
    for (final p in _active) {
      // A signed-out account still has its saved events to show.
      if (_signedOut(p) || await p.hasAccess()) return true;
    }
    return false;
  }

  @override
  Future<bool> requestAccess() async {
    var any = false;
    for (final p in _active) {
      if (_signedOut(p) || await p.hasAccess() || await p.requestAccess()) any = true;
    }
    return any;
  }

  /// Why the last read from a backend failed, or null when all succeeded.
  /// Shared by every read; [readEvents] says it for one read.
  String? lastError;

  /// How long one account may take to answer before the others are shown
  /// without it (its saved events, if any, stand in).
  static Duration accountTimeout = const Duration(seconds: 60);

  /// How long the saved copy of an account may take when its read failed or
  /// timed out: it must never wait on a stuck send.
  static Duration fallbackTimeout = const Duration(seconds: 20);

  /// Runs [f] on each ready backend, all at once: a slow or stuck account
  /// (a CalDAV server that stalls) must not hold up the others, and one
  /// failing doesn't hide the others. Returns why one failed, if any did.
  Future<(List<T>, String?)> _gather<T>(
      Future<(List<T>, String?)> Function(CalendarProvider) f,
      {Future<List<T>> Function(CalendarProvider)? fallback}) async {
    final answers = await Future.wait([
      for (final p in _active)
        () async {
          try {
            if (_signedOut(p)) {
              // Saved copy only, and no message: the notice with its
              // Sign in button says why.
              if (fallback != null) {
                return (await fallback(p).timeout(fallbackTimeout), null);
              }
              try {
                return await f(p);
              } catch (_) {
                return (<T>[], null);
              }
            }
            if (!await p.hasAccess()) return (<T>[], null);
            // Saved events shown because the server failed come with why.
            return await f(p).timeout(accountTimeout);
          } catch (e) {
            debugPrint('Calendar backend failed: $e');
            final why = e is CalendarException
                ? e.message
                : e is TimeoutException
                    ? tr('A calendar account did not answer in time.')
                    : '$e';
            var saved = <T>[];
            if (fallback != null) {
              try {
                saved = await fallback(p).timeout(fallbackTimeout);
              } catch (_) {}
            }
            return (saved, why);
          }
        }(),
    ]);
    // Every account's problem is kept (two accounts can fail for different
    // reasons), the same one only once.
    final problems = <String>[];
    final out = <T>[];
    for (final (list, why) in answers) {
      out.addAll(list);
      if (why != null && !problems.contains(why)) problems.add(why);
    }
    final problem = problems.isEmpty ? null : problems.join('\n');
    lastError = problem;
    return (out, problem);
  }

  @override
  Future<List<CalendarInfo>> listCalendars() async =>
      (await _gather((p) async =>
              (await p.listCalendars(), p is OfflineCalendar ? p.warning : null)))
          .$1;

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async =>
      (await readEvents(start, end)).events;

  /// [listEvents] with why an account failed in this very read (another
  /// read running meanwhile, for the reminders say, can't wipe it out).
  Future<({List<CalendarEvent> events, String? problem})> readEvents(
      DateTime start, DateTime end) async {
    final (events, problem) = await _gather<CalendarEvent>(
      (p) async {
        if (p is! OfflineCalendar) return (await p.listEvents(start, end), null);
        final r = await p.read(start, end);
        return (r.events, r.warning);
      },
      fallback: (p) async =>
          p is OfflineCalendar ? await p.savedEvents(start, end) : const [],
    );
    return (events: events, problem: problem);
  }

  /// Like [listEvents], but the online accounts answer from what is saved
  /// on the device, so it is quick. The device calendar is local anyway.
  Future<List<CalendarEvent>> savedEvents(DateTime start, DateTime end) async {
    final out = <CalendarEvent>[];
    for (final p in _active) {
      try {
        if (!_signedOut(p) && !await p.hasAccess()) continue;
        out.addAll(p is OfflineCalendar
            ? await p.savedEvents(start, end).timeout(fallbackTimeout)
            : await p.listEvents(start, end));
      } catch (e) {
        debugPrint('Saved events: $e');
      }
    }
    return out;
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
    EventExtras extras = const EventExtras(),
  }) async {
    // A default calendar of an account that was removed is ignored.
    CalendarProvider? owner;
    if (calendarId != null) {
      try {
        owner = _for(calendarId);
      } on CalendarException {
        owner = null;
      }
    }
    CalendarProvider? target = owner;
    if (target == null) {
      // A signed-in account beats the device calendar, so new events reach
      // Google/CalDAV unless a default calendar says otherwise. Google
      // first, then CalDAV.
      final order = [
        for (final k in [AccountKind.google, AccountKind.caldav])
          for (final a in accounts.slots
              .where((a) => a.kind == k && (a.isSet || a.needsSignIn)))
            a.provider,
        device,
      ];
      for (final p in order.where((p) => p.isAvailable || _signedOut(p))) {
        // A signed-out account keeps its place: the event waits for it.
        if (_signedOut(p) || await p.hasAccess()) {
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
      calendarId: owner != null && identical(owner, target) ? calendarId : null,
      attendees: attendees,
      extras: extras,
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
    EventExtras? extras,
  }) =>
      _for(event.calendarId).updateEvent(event,
          title: title,
          start: start,
          end: end,
          isAllDay: isAllDay,
          description: description,
          location: location,
          attendees: attendees,
          extras: extras);

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) =>
      _for(event.calendarId).loadDetails(event);

  @override
  Future<void> deleteEvent(CalendarEvent event) =>
      _for(event.calendarId).deleteEvent(event);
}
