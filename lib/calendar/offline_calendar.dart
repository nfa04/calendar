import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../storage/planner_store.dart';
import 'calendar_provider.dart';
import 'models.dart';

/// What all the offline calendars share: the database, and news for the
/// screens.
class CalendarOutbox {
  CalendarOutbox._();
  static final CalendarOutbox instance = CalendarOutbox._();

  /// Null until start-up has opened the database; until then (and in tests
  /// that don't set it) nothing is saved, only queued in memory.
  PlannerStore? store;

  void attach(PlannerStore s) => store = s;

  /// Changes made without a connection that are still waiting to be sent.
  final queued = ValueNotifier<int>(0);

  /// Bumped when waiting changes reached the server (or were refused), so the
  /// screens show the calendar's real state.
  final sent = ValueNotifier<int>(0);

  final _failures = <String>[];

  /// Changes the server refused when they were finally sent, as messages;
  /// each is returned once.
  List<String> takeFailures() {
    final out = [..._failures];
    _failures.clear();
    return out;
  }
}

/// Gives an online calendar (Google, CalDAV) a memory: the events it showed
/// last are kept on the device, and changes made without a connection wait
/// in an outbox until it is back, instead of failing.
///
/// Events created while offline get an id starting with [pendingPrefix];
/// editing or deleting one changes the waiting entry instead.
class OfflineCalendar implements CalendarProvider, CalendarCreator {
  OfflineCalendar(
    this.inner, {
    required this.source,
    required this.idPrefix,
    required this.account,
    this.retryEvery = const Duration(minutes: 1),
  });

  static const pendingPrefix = 'pending:';
  static bool isPendingId(String id) => id.startsWith(pendingPrefix);

  final CalendarProvider inner;

  /// The kind of account, as stored ('google', 'caldav').
  final String source;

  /// What the inner provider's calendar ids start with.
  final String idPrefix;

  /// Who is signed in, or null. When it changes, what was saved for the
  /// previous account is thrown away.
  final String? Function() account;

  /// How often waiting changes are retried while there are some.
  final Duration retryEvery;

  /// Why the server failed on the last read, when saved events were shown in
  /// its place. Null when the read worked or the device was simply offline.
  String? warning;

  PlannerStore? get _store => CalendarOutbox.instance.store;
  List<_Op>? _ops;
  var _memSeq = 0;
  final _resolved = <String, String>{}; // pending id -> the server's id
  Future<void> _lock = Future.value();
  Timer? _retry;

  /// Runs [f] after everything queued before it, so changes stay in order.
  Future<T> _locked<T>(Future<T> Function() f) {
    final r = _lock.then((_) => f());
    _lock = r.then((_) {}, onError: (_) {});
    return r;
  }

  // --- CalendarProvider: passed through ----------------------------------------

  @override
  bool get isAvailable => inner.isAvailable;
  @override
  bool get canWriteAttendees => inner.canWriteAttendees;
  @override
  Future<bool> hasAccess() => inner.hasAccess();
  @override
  Future<bool> requestAccess() => inner.requestAccess();

  /// Calendars are made on the server right away (not queued), since
  /// events can't be filed in one that doesn't exist yet.
  @override
  bool get canCreateCalendars {
    final i = inner;
    return i is CalendarCreator && (i as CalendarCreator).canCreateCalendars;
  }

  @override
  Future<String> createCalendar({required String name, String? colorHex}) async {
    final i = inner;
    if (i is! CalendarCreator) {
      throw const CalendarException('This account cannot create calendars.');
    }
    final id = await (i as CalendarCreator)
        .createCalendar(name: name, colorHex: colorHex);
    // The saved list would otherwise hide the new calendar until the next
    // successful read.
    (await SharedPreferences.getInstance()).remove(_calendarsKey);
    return id;
  }

  // --- Reading ---------------------------------------------------------------

  String get _calendarsKey => 'calendar_cache_list_$source';

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    await _locked(_queue); // checks the account
    final p = await SharedPreferences.getInstance();
    try {
      final list = await inner.listCalendars();
      await p.setString(
          _calendarsKey, jsonEncode([for (final c in list) _calendarToJson(c)]));
      return list;
    } on CalendarException catch (e) {
      final saved = p.getString(_calendarsKey);
      if (saved == null) rethrow;
      if (!e.noConnection) warning = e.message;
      return [
        for (final m in jsonDecode(saved) as List)
          _calendarFromJson(m as Map<String, dynamic>),
      ];
    }
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    final r = await read(start, end);
    warning = r.warning;
    return r.events;
  }

  /// [listEvents] with why saved events stand in for the server's, for
  /// this read alone ([warning] is whichever read finished last).
  Future<({List<CalendarEvent> events, String? warning})> read(
      DateTime start, DateTime end) async {
    String? warning;
    // Send what is waiting first, so the server's answer already has it.
    if ((await _locked(_queue)).isNotEmpty) await flush();
    List<CalendarEvent> base;
    // A change sent while this read is on its way may not be in its answer.
    final sentBefore = [..._sentSinceRead];
    // The calendars that did not answer (none when all did).
    Set<String> failed = const {};
    try {
      base = await inner.listEvents(start, end);
    } on PartialReadException catch (e) {
      // Some calendars answered: theirs are fresh, the others as saved.
      // A calendar switched off here is not worth a message.
      if (!e.noConnection && !e.failedCalendars.every(isHidden)) {
        warning = e.message;
      }
      failed = e.failedCalendars;
      final store = _store;
      base = [
        ...e.events,
        if (store != null)
          for (final c in await _cached(store, start, end))
            if (failed.contains(c.calendarId)) c,
      ];
    } on CalendarException catch (e) {
      final store = _store;
      if (store == null) rethrow;
      if (!e.noConnection) warning = e.message;
      base = await _cached(store, start, end);
      // Nothing new to save.
      final ops = await _locked(() async => [...await _queue()]);
      return (
        events: _overlay(base, [..._sentSinceRead, ...ops], start, end),
        warning: warning,
      );
    }
    // Saved in the background: the events are shown without waiting for
    // the database. Writes run in order, so a later read sees this one.
    final store = _store;
    if (store != null) {
      _saving = store
          .replaceCachedEvents(source, start, end, [
            for (final e in base)
              (
                e.start.millisecondsSinceEpoch,
                e.end.millisecondsSinceEpoch,
                jsonEncode(_eventToJson(e)),
              ),
          ])
          .catchError((Object e) => debugPrint('Event cache: $e'));
    }
    // The server's answer (and now the saved copy) has the changes sent
    // before this read, where it covers them: wholly inside this range, in
    // a calendar that answered. Those are done; laid over the answer they
    // would undo what happened since on another device.
    _sentSinceRead.removeWhere((op) =>
        sentBefore.contains(op) && _answeredBy(op, start, end, failed));
    final ops = await _locked(() async => [...await _queue()]);
    return (
      events: _overlay(base, [..._sentSinceRead, ...ops], start, end),
      warning: warning,
    );
  }

  /// Whether a read of [from, to) where [failed] didn't answer has [op].
  static bool _answeredBy(_Op op, DateTime from, DateTime to, Set<String> failed) {
    bool inside(CalendarEvent e) =>
        e.start.isBefore(to) && (e.end.isAfter(from) || !e.start.isBefore(from));
    final positions = [
      op.event,
      if (op.kind == _Kind.update) op.edit!.applyTo(op.event),
    ];
    if (!positions.every(inside)) return false;
    // (A new event without a calendar asked for has the one the account
    // picks by the same rule: its own calendar, else the first writable.)
    return !failed.contains(op.event.calendarId);
  }

  /// Whether a calendar is switched off on this device (set by the
  /// calendar service): its read failures aren't worth a message.
  static bool Function(String calendarId) isHidden = (_) => false;

  /// Changes that reached the server but that no read has brought back yet.
  /// When a read then fails, they are laid over the saved copy, which
  /// doesn't have them: an event made a moment ago must not vanish because
  /// the next read went wrong.
  final _sentSinceRead = <_Op>[];

  void _sent(_Op op) {
    _sentSinceRead.add(op);
    if (_sentSinceRead.length > 200) _sentSinceRead.removeAt(0);
  }

  /// The last cache write, so a read of saved events waits for it.
  Future<void> _saving = Future.value();

  Future<List<CalendarEvent>> _cached(
      PlannerStore store, DateTime start, DateTime end) async {
    await _saving;
    return [
      for (final j in await store.cachedEvents(source, start, end))
        _eventFromJson(jsonDecode(j) as Map<String, dynamic>),
    ];
  }

  /// The events saved on the device for [start, end), with the waiting
  /// changes applied, without asking the server. Shown while [listEvents]
  /// is still on its way.
  Future<List<CalendarEvent>> savedEvents(DateTime start, DateTime end) async {
    final store = _store;
    if (store == null) return const [];
    final ops = await _locked(() async => [...await _queue()]);
    return _overlay(
        await _cached(store, start, end), [..._sentSinceRead, ...ops], start, end);
  }

  /// [base] as it will look once the waiting changes are sent.
  static List<CalendarEvent> _overlay(
      List<CalendarEvent> base, List<_Op> ops, DateTime from, DateTime to) {
    bool inRange(CalendarEvent e) =>
        e.start.isBefore(to) && (e.end.isAfter(from) || !e.start.isBefore(from));
    // Occurrences of a repeating CalDAV event share the id; the start tells
    // them apart.
    bool same(CalendarEvent a, CalendarEvent b) => a.id == b.id && a.start == b.start;
    final out = [...base];
    for (final op in ops) {
      switch (op.kind) {
        case _Kind.create:
          // A sent one may already be in what the server answered.
          if (inRange(op.event) && !out.any((e) => e.id == op.event.id)) {
            out.add(op.event);
          }
        case _Kind.update:
          final i = out.indexWhere((e) => same(e, op.event));
          final changed = op.edit!.applyTo(i >= 0 ? out.removeAt(i) : op.event);
          // A sent change the server's answer already has (moved, so it
          // wasn't found at its old time).
          if (i < 0 && out.any((e) => same(e, changed))) continue;
          if (inRange(changed)) out.add(changed);
        case _Kind.delete:
          out.removeWhere((e) => same(e, op.event));
      }
    }
    return out;
  }

  // --- Writing ---------------------------------------------------------------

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
      _locked(() async {
        Future<CalendarEvent> made(String id) async => CalendarEvent(
              id: id,
              // Shown in the calendar it will most likely land in.
              calendarId: calendarId ?? await _likelyDefault(),
              title: title,
              start: start,
              end: end,
              isAllDay: isAllDay,
              description: description,
              location: location,
              attendees: attendees,
              extras: extras,
              recurring: extras.repeat != null,
            );
        if ((await _queue()).isEmpty) {
          try {
            final id = await inner.createEvent(
                title: title,
                start: start,
                end: end,
                isAllDay: isAllDay,
                description: description,
                location: location,
                calendarId: calendarId,
                attendees: attendees,
                extras: extras);
            // A repeating event comes back as occurrences, which a read
            // must bring; one occurrence laid over could be wrong.
            if (extras.repeat == null) {
              _sent(_Op(_Kind.create, await made(id), calendarId: calendarId));
            }
            return id;
          } on CalendarException catch (e) {
            if (!e.offline) rethrow;
          }
        }
        final event = await made('$pendingPrefix$source:${_random()}');
        await _enqueue(_Op(_Kind.create, event, calendarId: calendarId));
        return event.id;
      });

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
      _locked(() async {
        final edit = _Edit(
            title: title,
            start: start,
            end: end,
            isAllDay: isAllDay,
            description: description,
            location: location,
            attendees: attendees,
            extras: extras);
        final ops = await _queue();
        final create = _waitingCreate(ops, event);
        if (create != null) {
          create.event = edit.applyTo(create.event);
          await _store?.updateOutbox(create.seq, create.toJson());
          return;
        }
        final target = _resolve(event);
        if (ops.isEmpty) {
          try {
            await inner.updateEvent(target,
                title: title,
                start: start,
                end: end,
                isAllDay: isAllDay,
                description: description,
                location: location,
                attendees: attendees,
                extras: extras);
            if (extras?.repeat == null) _sent(_Op(_Kind.update, target, edit: edit));
            return;
          } on CalendarException catch (e) {
            if (!e.offline) rethrow;
          }
        }
        await _enqueue(_Op(_Kind.update, target, edit: edit));
      });

  /// From the server when it can be reached; otherwise the event as it is,
  /// with waiting changes (a new event that hasn't been sent has all of it).
  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    if (isPendingId(event.id)) return event;
    try {
      return await inner.loadDetails(event);
    } on CalendarException catch (e) {
      if (!e.offline) rethrow;
      return event;
    }
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) => _locked(() async {
        final ops = await _queue();
        final create = _waitingCreate(ops, event);
        if (create != null) {
          // Never sent, so there is nothing to delete on the server.
          ops.remove(create);
          await _store?.removeFromOutbox(create.seq);
          CalendarOutbox.instance.queued.value--;
          return;
        }
        final target = _resolve(event);
        if (ops.isEmpty) {
          try {
            await inner.deleteEvent(target);
            _sent(_Op(_Kind.delete, target));
            return;
          } on CalendarException catch (e) {
            if (!e.offline) rethrow;
          }
        }
        await _enqueue(_Op(_Kind.delete, target));
      });

  _Op? _waitingCreate(List<_Op> ops, CalendarEvent e) => isPendingId(e.id)
      ? ops.where((o) => o.kind == _Kind.create && o.event.id == e.id).firstOrNull
      : null;

  /// An event created offline that has been sent since: the server's id.
  CalendarEvent _resolve(CalendarEvent e) {
    if (!isPendingId(e.id)) return e;
    final real = _resolved[e.id];
    if (real == null) {
      throw const CalendarException(
          'This event was already sent to the calendar. Reload and try again.');
    }
    return _copy(e, id: real);
  }

  /// The calendar the inner provider picks when none is given, as far as the
  /// saved calendar list tells.
  Future<String> _likelyDefault() async {
    final saved = (await SharedPreferences.getInstance()).getString(_calendarsKey);
    if (saved == null) return idPrefix;
    final writable = [
      for (final m in jsonDecode(saved) as List)
        if ((m as Map)['ro'] != true) m['id'] as String,
    ];
    if (writable.isEmpty) return idPrefix;
    final own = '$idPrefix${account()}';
    return writable.contains(own) ? own : writable.first;
  }

  // --- The outbox ------------------------------------------------------------

  /// The waiting changes, loaded on first use. Call inside [_locked].
  Future<List<_Op>> _queue() async {
    await _checkAccount();
    final have = _ops;
    if (have != null) return have;
    final store = _store;
    final ops = _ops = [
      if (store != null)
        for (final (seq, json) in await store.loadOutbox(source))
          ?_Op.fromJson(seq, json),
    ];
    CalendarOutbox.instance.queued.value += ops.length;
    if (ops.isNotEmpty) _startRetry();
    return ops;
  }

  String? _knownAccount;
  var _accountChecked = false;

  Future<void> _checkAccount() async {
    final now = account();
    if (_accountChecked && now == _knownAccount) return;
    final p = await SharedPreferences.getInstance();
    final key = 'calendar_cache_account_$source';
    if (p.getString(key) != now) {
      // Another account (or none): its events and changes are not ours.
      await _store?.clearCalendarCache(source);
      await p.remove(_calendarsKey);
      if (_ops != null) CalendarOutbox.instance.queued.value -= _ops!.length;
      _ops = null;
      _sentSinceRead.clear();
      now == null ? await p.remove(key) : await p.setString(key, now);
    }
    _knownAccount = now;
    _accountChecked = true;
  }

  Future<void> _enqueue(_Op op) async {
    final store = _store;
    op.seq = store == null ? ++_memSeq : await store.addToOutbox(source, op.toJson());
    (await _queue()).add(op);
    CalendarOutbox.instance.queued.value++;
    _startRetry();
  }

  void _startRetry() => _retry ??= Timer.periodic(retryEvery, (_) => flush());

  /// Sends the waiting changes, oldest first, until the server can't be
  /// reached. A change the server refuses is dropped and reported.
  Future<void> flush() => _locked(() async {
        final ops = await _queue();
        var changed = false;
        while (ops.isNotEmpty) {
          final op = ops.first;
          try {
            await _send(op);
          } on CalendarException catch (e) {
            if (e.offline) break;
            _fail(op, e.message);
          } catch (e) {
            _fail(op, '$e');
          }
          ops.removeAt(0);
          await _store?.removeFromOutbox(op.seq);
          CalendarOutbox.instance.queued.value--;
          changed = true;
        }
        if (ops.isEmpty) {
          _retry?.cancel();
          _retry = null;
        }
        if (changed) CalendarOutbox.instance.sent.value++;
      });

  Future<void> _send(_Op op) async {
    final e = op.event;
    switch (op.kind) {
      case _Kind.create:
        final id = _resolved[e.id] = await inner.createEvent(
            title: e.title,
            start: e.start,
            end: e.end,
            isAllDay: e.isAllDay,
            description: e.description,
            location: e.location,
            calendarId: op.calendarId,
            attendees: e.attendees,
            extras: e.extras);
        if (e.extras.repeat == null) {
          _sent(_Op(_Kind.create, _copy(e, id: id), calendarId: op.calendarId));
        }
      case _Kind.update:
        final x = op.edit!;
        await inner.updateEvent(e,
            title: x.title,
            start: x.start,
            end: x.end,
            isAllDay: x.isAllDay,
            description: x.description,
            location: x.location,
            attendees: x.attendees,
            extras: x.extras);
        if (x.extras?.repeat == null) _sent(op);
      case _Kind.delete:
        await inner.deleteEvent(e);
        _sent(op);
    }
  }

  void _fail(_Op op, String why) {
    debugPrint('Calendar change dropped: $why');
    CalendarOutbox.instance._failures.add(tr('Could not send "{title}" to the calendar: {error}',
        {'title': op.edit?.title ?? op.event.title, 'error': why}));
  }

  /// Stops retrying (tests).
  void dispose() {
    _retry?.cancel();
    _retry = null;
  }

  static String _random() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}

// --- Stored forms ---------------------------------------------------------------

enum _Kind { create, update, delete }

/// The fields an update changes; null leaves a field alone, and an empty
/// description or location clears it (as in [CalendarProvider.updateEvent]).
class _Edit {
  const _Edit({
    this.title,
    this.start,
    this.end,
    this.isAllDay,
    this.description,
    this.location,
    this.attendees,
    this.extras,
  });

  final String? title, description, location;
  final DateTime? start, end;
  final bool? isAllDay;
  final List<Attendee>? attendees;
  final EventExtras? extras;

  CalendarEvent applyTo(CalendarEvent e) => CalendarEvent(
        id: e.id,
        calendarId: e.calendarId,
        title: title ?? e.title,
        start: start ?? e.start,
        end: end ?? e.end,
        isAllDay: isAllDay ?? e.isAllDay,
        description: description == null
            ? e.description
            : description!.isEmpty
                ? null
                : description,
        location: location == null
            ? e.location
            : location!.isEmpty
                ? null
                : location,
        attendees: attendees ?? e.attendees,
        extras: extras?.over(e.extras) ?? e.extras,
        recurring: extras?.repeat == null ? e.recurring : extras!.repeat!.isNotEmpty,
        canChangeRepeat: e.canChangeRepeat,
        // No longer repeating: an ordinary event again.
        canChangeOccurrence: extras?.repeat == '' || e.canChangeOccurrence,
      );

  Map<String, Object?> toJson() => {
        't': ?title,
        's': ?start?.toIso8601String(),
        'e': ?end?.toIso8601String(),
        'ad': ?isAllDay,
        'd': ?description,
        'l': ?location,
        'p': ?_peopleToJson(attendees),
        if (extras != null) 'x': extras!.toJson(),
      };

  static _Edit fromJson(Map<String, dynamic> m) => _Edit(
        title: m['t'] as String?,
        start: m['s'] == null ? null : DateTime.parse(m['s'] as String),
        end: m['e'] == null ? null : DateTime.parse(m['e'] as String),
        isAllDay: m['ad'] as bool?,
        description: m['d'] as String?,
        location: m['l'] as String?,
        attendees: m['p'] == null ? null : _peopleFromJson(m['p'] as List),
        extras: m['x'] == null ? null : EventExtras.fromJson(m['x'] as Map<String, dynamic>),
      );
}

class _Op {
  _Op(this.kind, this.event, {this.calendarId, this.edit});

  int seq = 0;
  final _Kind kind;

  /// For a create the new event (still editable); otherwise the event the
  /// change is about, as it was when the change was made.
  CalendarEvent event;

  /// For a create: the calendar asked for, null for the default one.
  final String? calendarId;
  final _Edit? edit;

  String toJson() => jsonEncode({
        'k': kind.name,
        'ev': _eventToJson(event),
        'cal': ?calendarId,
        if (edit != null) 'x': edit!.toJson(),
      });

  static _Op? fromJson(int seq, String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return _Op(
        _Kind.values.byName(m['k'] as String),
        _eventFromJson(m['ev'] as Map<String, dynamic>),
        calendarId: m['cal'] as String?,
        edit: m['x'] == null ? null : _Edit.fromJson(m['x'] as Map<String, dynamic>),
      )..seq = seq;
    } catch (e) {
      debugPrint('Unreadable calendar change skipped: $e');
      return null;
    }
  }
}

CalendarEvent _copy(CalendarEvent e, {required String id}) => e.copyWith(id: id);

// Local times are written without an offset, so an all-day event stays on
// its day when the device's time zone changes.
Map<String, Object?> _eventToJson(CalendarEvent e) => {
      'id': e.id,
      'cal': e.calendarId,
      't': e.title,
      's': e.start.toIso8601String(),
      'e': e.end.toIso8601String(),
      if (e.isAllDay) 'ad': true,
      'd': ?e.description,
      'l': ?e.location,
      if (e.attendees.isNotEmpty) 'p': _peopleToJson(e.attendees),
      if (!e.extras.isEmpty) 'x': e.extras.toJson(),
      if (e.recurring) 'rec': true,
      if (!e.canChangeRepeat) 'norep': true,
      if (!e.canChangeOccurrence) 'noocc': true,
    };

CalendarEvent _eventFromJson(Map<String, dynamic> m) => CalendarEvent(
      id: m['id'] as String,
      calendarId: m['cal'] as String,
      title: m['t'] as String,
      start: DateTime.parse(m['s'] as String),
      end: DateTime.parse(m['e'] as String),
      isAllDay: m['ad'] == true,
      description: m['d'] as String?,
      location: m['l'] as String?,
      attendees: m['p'] == null ? const [] : _peopleFromJson(m['p'] as List),
      extras: EventExtras.fromJson(m['x'] as Map<String, dynamic>?),
      recurring: m['rec'] == true,
      canChangeRepeat: m['norep'] != true,
      canChangeOccurrence: m['noocc'] != true,
    );

List<Map<String, String>>? _peopleToJson(List<Attendee>? list) => list == null
    ? null
    : [
        for (final a in list) {'m': a.email, 'n': ?a.name},
      ];

List<Attendee> _peopleFromJson(List list) => [
      for (final p in list)
        Attendee(email: (p as Map)['m'] as String, name: p['n'] as String?),
    ];

Map<String, Object?> _calendarToJson(CalendarInfo c) => {
      'id': c.id,
      'n': c.name,
      'c': ?c.colorHex,
      'a': ?c.accountName,
      if (c.readOnly) 'ro': true,
      if (c.defaultReminders != null)
        'dr': [for (final d in c.defaultReminders!) d.inMinutes],
    };

CalendarInfo _calendarFromJson(Map<String, dynamic> m) => CalendarInfo(
      id: m['id'] as String,
      name: m['n'] as String,
      colorHex: m['c'] as String?,
      accountName: m['a'] as String?,
      readOnly: m['ro'] == true,
      defaultReminders: m['dr'] == null
          ? null
          : [for (final n in m['dr'] as List) Duration(minutes: (n as num).toInt())],
    );
