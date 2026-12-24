import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../problems.dart';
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

  /// Old way of telling her about refused changes (a message, once). Now
  /// each has a lasting entry in the [ProblemCenter] and its change is kept
  /// (see [retryFailed]), so this is always empty; kept for callers.
  List<String> takeFailures() {
    final out = [..._failures];
    _failures.clear();
    return out;
  }

  final _calendars = <String, OfflineCalendar>{};

  void _register(OfflineCalendar c) => _calendars[c.source] = c;
  void _unregister(OfflineCalendar c) {
    if (identical(_calendars[c.source], c)) _calendars.remove(c.source);
  }

  /// Sends a change the server refused once more. [id] is the id of its
  /// [Problem] (`calendar:failed:<source>:<n>`).
  Future<void> retryFailed(String id) async {
    for (final c in [..._calendars.values]) {
      if (await c.retryFailed(id)) return;
    }
  }

  /// Gives up on a change the server refused (its event disappears).
  Future<void> discardFailed(String id) async {
    for (final c in [..._calendars.values]) {
      if (await c.discardFailed(id)) return;
    }
  }

  /// Files a refused new event in another calendar ([calendarId], a calendar
  /// of the same account) and sends it again.
  Future<void> moveFailed(String id, String calendarId) async {
    for (final c in [..._calendars.values]) {
      if (await c.moveFailed(id, calendarId)) return;
    }
  }

  /// The new events made under a previous account of [source] are sent to
  /// the account now signed in (edits and deletions of the old account's
  /// events can't be, and are dropped).
  Future<void> sendOldAccountChanges(String source) async =>
      _calendars[source]?.sendOldAccountChanges();

  /// Deletes the changes made under a previous account of [source].
  Future<void> discardOldAccountChanges(String source) async =>
      _calendars[source]?.discardOldAccountChanges();
}

/// Gives an online calendar (Google, CalDAV) a memory: the events it showed
/// last are kept on the device, and changes made without a connection wait
/// in an outbox until it is back, instead of failing.
///
/// Four lists of changes, all kept in the database:
/// - waiting (outbox): not sent yet; events made here start with
///   [pendingPrefix] until sent.
/// - sent: reached the server, but no read that started afterwards has
///   brought them back yet. They are laid over what a read answers (Google
///   and iCloud can answer from before a change) until a read confirms them.
/// - failed: the server refused them when they were finally sent. Never
///   thrown away: she decides (try again, other calendar, discard). A
///   refused new event stays visible with an id starting with
///   [notSavedPrefix].
/// - from a previous account: kept until she says where they go.
class OfflineCalendar implements CalendarProvider, CalendarCreator {
  OfflineCalendar(
    this.inner, {
    required this.source,
    required this.idPrefix,
    required this.account,
    this.retryEvery = const Duration(minutes: 1),
  }) {
    CalendarOutbox.instance._register(this);
  }

  static const pendingPrefix = 'pending:';
  static bool isPendingId(String id) => id.startsWith(pendingPrefix);

  /// A new event the server refused: shown, marked as not saved.
  static const notSavedPrefix = 'notsaved:';
  static bool isNotSavedId(String id) => id.startsWith(notSavedPrefix);

  /// How long a sent change stays laid over the answers when no read
  /// brings it back (and at least one read worked since).
  static const sentKeptFor = Duration(minutes: 2);

  /// The clock (tests).
  static DateTime Function() clock = DateTime.now;

  final CalendarProvider inner;

  /// The kind of account, as stored ('google', 'caldav').
  final String source;

  /// What the inner provider's calendar ids start with.
  final String idPrefix;

  /// Who is signed in, or null. When it changes, what was saved for the
  /// previous account is thrown away (its waiting changes are not).
  final String? Function() account;

  /// How often waiting changes are retried while there are some.
  final Duration retryEvery;

  /// Why the server failed on the last read, when saved events were shown in
  /// its place. Null when the read worked or the device was simply offline.
  String? warning;

  PlannerStore? get _store => CalendarOutbox.instance.store;

  // Loaded together on first use ([_queue]).
  List<_Op>? _ops; // waiting
  final _sentOps = <_Op>[]; // sent, maybe confirmed (kept while reads run)
  var _foreign = <_Op>[]; // waiting, made under another account
  final _failed = <_Op>[]; // refused
  Future<void>? _loading;

  var _memSeq = 0;
  final _resolved = <String, String>{}; // pending id -> the server's id
  final _learnedCalendar = <String, String>{}; // server id -> its calendar
  Future<void> _lock = Future.value();
  Timer? _retry;

  /// Reads: numbered when they start; the ones still running.
  var _readNo = 0;
  final _inFlight = <int>{};

  /// Network requests of writes in progress (they hold [_lock]).
  var _sending = 0;

  /// Runs [f] after everything queued before it, so changes stay in order.
  Future<T> _locked<T>(Future<T> Function() f) {
    final r = _lock.then((_) => f());
    _lock = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<T> _net<T>(Future<T> Function() f) async {
    _sending++;
    try {
      return await f();
    } finally {
      _sending--;
    }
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
    await _queue(); // checks the account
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
    // Send what is waiting first, so the server's answer already has it.
    // (Not while a send is stuck: that would hold this read up with it.)
    final waiting = await _queue();
    if (waiting.isNotEmpty && _sending == 0) await flush();
    // Numbered when it starts: a change counts as "read back" only by a
    // read that started after the change reached the server.
    final no = ++_readNo;
    _inFlight.add(no);
    try {
      return await _read(no, start, end);
    } finally {
      _inFlight.remove(no);
      _purgeSent();
    }
  }

  Future<({List<CalendarEvent> events, String? warning})> _read(
      int no, DateTime start, DateTime end) async {
    String? warning;
    List<CalendarEvent> base;
    // The calendars that did not answer (none when all did).
    Set<String> failed = const {};
    try {
      base = await inner.listEvents(start, end);
    } on PartialReadException catch (e) {
      _connection(!e.noConnection);
      // Some calendars answered: theirs are fresh, the others as saved.
      // A calendar switched off here is not worth a message.
      if (!e.noConnection && !e.failedCalendars.every(isHidden)) {
        warning = e.message;
      }
      failed = e.failedCalendars;
      base = [
        ...e.events,
        if (_store != null)
          for (final c in await _cachedSafe(start, end))
            if (failed.contains(c.calendarId)) c,
      ];
    } on CalendarException catch (e) {
      _connection(!e.noConnection);
      if (_store == null) rethrow;
      if (!e.noConnection) warning = e.message;
      // Nothing new to save, nothing confirmed.
      final saved = await _cachedSafe(start, end);
      final ops = [...await _queue()];
      return (
        events: _overlay(saved, [..._sentFor(no), ...ops, ..._failedCreates], start, end),
        warning: warning,
      );
    }
    if (failed.isEmpty) _connection(true);
    final ops = [...await _queue()];
    _learn(base);
    _confirm(no, start, end, failed, base);
    await _verify(no, start, end, failed, base);
    // What the server has plus the changes it may not show yet: that is
    // what is saved. The waiting and refused ones are not (they are saved
    // on their own, and would otherwise show twice once sent).
    final server = _overlay(base, _sentFor(no), start, end);
    _saveCache(no, start, end, server);
    return (
      events: _overlay(server, [...ops, ..._failedCreates], start, end),
      warning: warning,
    );
  }

  /// Which accounts could reach their server at their last read. The status
  /// line says "offline" when none could, and goes at once when one can.
  static final _reached = <String, bool>{};

  void _connection(bool reached) {
    _reached[source] = reached;
    if (reached) {
      ConnectionStatus.instance.markOnline();
    } else if (_reached.values.every((r) => !r)) {
      ConnectionStatus.instance.markOffline();
    }
  }

  /// Whether a calendar is switched off on this device (set by the
  /// calendar service): its read failures aren't worth a message.
  static bool Function(String calendarId) isHidden = (_) => false;

  // --- The saved copy ------------------------------------------------------------

  /// The last cache write, so a read of saved events waits for it.
  Future<void> _saving = Future.value();

  /// The ranges written to the saved copy and by which read: an older read
  /// that finishes late never overwrites a newer one's answer.
  final _written = <(DateTime, DateTime, int)>[];

  void _saveCache(int no, DateTime start, DateTime end, List<CalendarEvent> events) {
    final store = _store;
    if (store == null) return;
    if (_written.any((w) => w.$3 > no && w.$1.isBefore(end) && w.$2.isAfter(start))) {
      return;
    }
    _written.add((start, end, no));
    if (_written.length > 64) _written.removeAt(0);
    final rows = [
      for (final e in events)
        (
          e.start.millisecondsSinceEpoch,
          e.end.millisecondsSinceEpoch,
          jsonEncode(_eventToJson(e)),
        ),
    ];
    // Saved in the background: the events are shown without waiting for
    // the database. Writes run in order, so a later read sees this one.
    _saving = _saving
        .then((_) => store.replaceCachedEvents(source, start, end, rows))
        .then((_) => _dbOk(), onError: (Object e) => _dbFailed(e));
  }

  Future<List<CalendarEvent>> _cached(DateTime start, DateTime end) async {
    final store = _store!;
    await _saving;
    return [
      for (final j in await store.cachedEvents(source, start, end))
        _eventFromJson(jsonDecode(j) as Map<String, dynamic>),
    ];
  }

  /// The saved copy, or nothing when the database fails (what was sent
  /// still shows, from memory).
  Future<List<CalendarEvent>> _cachedSafe(DateTime start, DateTime end) async {
    try {
      final r = await _cached(start, end);
      _dbOk();
      return r;
    } catch (e) {
      _dbFailed(e);
      return const [];
    }
  }

  String get _dbProblemId => 'calendar:db:$source';

  void _dbFailed(Object e) {
    debugPrint('Event cache: $e');
    ProblemCenter.instance.report(Problem(
      id: _dbProblemId,
      source: 'calendar',
      message: tr('Your calendar events could not be saved on this device.'),
      detail: '$e',
    ));
  }

  void _dbOk() => ProblemCenter.instance.clear(_dbProblemId);

  /// The events saved on the device for [start, end), with the changes
  /// that were sent or are waiting applied, without asking the server (and
  /// without waiting for a send in progress). Shown while [listEvents] is
  /// still on its way.
  Future<List<CalendarEvent>> savedEvents(DateTime start, DateTime end) async {
    if (_store == null) return const [];
    final ops = [...await _queue()];
    final saved = await _cachedSafe(start, end);
    return _overlay(
        saved, [..._sentFor(_readNo + 1), ...ops, ..._failedCreates], start, end);
  }

  // --- Sent changes ----------------------------------------------------------------

  /// The sent changes a read numbered [no] must lay over its answer: the ones
  /// no read has confirmed yet, and the ones confirmed only by a read that
  /// started after this one did (this read's answer may predate them).
  Iterable<_Op> _sentFor(int no) =>
      _sentOps.where((s) => !s.confirmed || s.afterNo >= no);

  Iterable<_Op> get _failedCreates => _failed.where((o) => o.kind == _Kind.create);

  Future<void> _sent(_Op op) async {
    op.sentAt = clock();
    op.afterNo = _readNo;
    op.acct = account();
    final merged = _mergeSent(op);
    if (merged != null) {
      await _persist(() => _store?.updateSent(merged.seq, merged.toJson()));
      return;
    }
    _sentOps.add(op);
    while (_sentOps.length > 200) {
      final old = _sentOps.removeAt(0);
      _forget(old);
    }
    await _persist(() async {
      final store = _store;
      if (store != null) op.seq = await store.addSent(source, op.toJson());
    });
  }

  Future<void> _persist(Future<void>? Function() f) async {
    try {
      await f();
    } catch (e) {
      _dbFailed(e);
    }
  }

  Future<void> _removeRow(_Op op) => _persist(() => op.inFailedTable
      ? _store?.removeFailed(op.seq)
      : _store?.removeFromOutbox(op.seq));

  void _forget(_Op s) {
    final store = _store;
    if (store == null || s.seq == 0) return;
    unawaited(store
        .removeSent(s.seq)
        .then<void>((_) {}, onError: (Object e) => _dbFailed(e)));
  }

  /// A change to an event that an earlier unconfirmed change already moved
  /// or edited folds into that one: otherwise a read that has the event at
  /// its final place would also get the first change laid over it.
  _Op? _mergeSent(_Op op) {
    if (op.kind != _Kind.update) return null;
    for (final prior in _sentOps.reversed) {
      if (prior.confirmed || prior.event.id != op.event.id) continue;
      if (prior.kind == _Kind.delete) return null;
      final r = prior.event.extras.repeat;
      if (prior.kind == _Kind.create && r != null && r.isNotEmpty) return null;
      final now = prior.kind == _Kind.create
          ? prior.event
          : prior.edit!.applyTo(prior.event);
      if (!_same(now, op.event)) return null;
      if (prior.kind == _Kind.create) {
        prior.event = op.edit!.applyTo(prior.event);
      } else {
        prior.edit = prior.edit!.then(op.edit!);
      }
      prior.afterNo = op.afterNo;
      prior.sentAt = op.sentAt;
      return prior;
    }
    return null;
  }

  /// Settles the sent changes that this read (numbered [no], of
  /// [from, to)) shows to have reached the server, or that are old enough.
  void _confirm(int no, DateTime from, DateTime to, Set<String> failed,
      List<CalendarEvent> base) {
    final now = clock();
    for (final s in [..._sentOps]) {
      if (s.confirmed || s.afterNo >= no) continue;
      if (failed.contains(s.event.calendarId)) continue;
      final old = s.sentAt != null && now.difference(s.sentAt!) > sentKeptFor;
      if (old || _readBack(s, from, to, base)) _settle(s);
    }
  }

  /// A list may lag behind a change; asking for the one event is up to date.
  /// So a change this read didn't bring back is checked by id: an event that
  /// is gone, or changed again elsewhere (her phone), is not laid over any
  /// more. One that is there as she left it just hasn't reached the list.
  Future<void> _verify(int no, DateTime from, DateTime to, Set<String> failed,
      List<CalendarEvent> base) async {
    final todo = [
      for (final s in _sentOps)
        if (!s.confirmed &&
            s.afterNo < no &&
            !failed.contains(s.event.calendarId) &&
            _worthAsking(s, from, to, base))
          s,
    ];
    if (todo.isEmpty) return;
    await Future.wait([for (final s in todo) _ask(s)]);
  }

  static bool _worthAsking(
      _Op s, DateTime from, DateTime to, List<CalendarEvent> base) {
    switch (s.kind) {
      case _Kind.create:
        final r = s.event.extras.repeat;
        return (r == null || r.isEmpty) && _inRange(s.event, from, to);
      case _Kind.update:
        if (s.edit!.extras?.repeat != null) return false;
        // Laid over this answer it either shows the event at its new place,
        // or changes the event that is in the answer.
        return _inRange(s.edit!.applyTo(s.event), from, to) ||
            base.any((e) => _same(e, s.event));
      case _Kind.delete:
        return false;
    }
  }

  Future<void> _ask(_Op s) async {
    try {
      final server = await inner.loadDetails(s.event).timeout(const Duration(seconds: 5));
      final changed = s.kind == _Kind.update ? s.edit!.applyTo(s.event) : s.event;
      bool looksLike(CalendarEvent a, CalendarEvent b) =>
          a.start.isAtSameMomentAs(b.start) &&
          a.end.isAtSameMomentAs(b.end) &&
          a.title == b.title;
      if (!looksLike(server, s.event) && !looksLike(server, changed)) _settle(s);
    } on CalendarException catch (e) {
      if (!e.offline && _isGone(e)) _settle(s);
    } catch (_) {
      // Can't tell: keep it laid over.
    }
  }

  void _settle(_Op s) {
    s.confirmed = true;
    _forget(s);
  }

  /// Whether [base] (a read of [from, to)) shows what [s] did.
  static bool _readBack(_Op s, DateTime from, DateTime to, List<CalendarEvent> base) {
    final ev = s.event;
    switch (s.kind) {
      case _Kind.create:
        final r = ev.extras.repeat;
        final ids = {ev.id, ?ev.extras.newId};
        // A repeating event comes back as occurrences: any one will do.
        return base.any((e) =>
            _isNew(e, ev) ||
            (r != null && r.isNotEmpty && ids.any((i) => e.id.startsWith('${i}_'))));
      case _Kind.update:
        final x = s.edit!;
        if (x.extras?.repeat != null) return false; // only time settles it
        final changed = x.applyTo(ev);
        if (!_inRange(changed, from, to)) return false;
        return base.any((e) =>
            e.id == ev.id &&
            e.start.isAtSameMomentAs(changed.start) &&
            (x.end == null || e.end.isAtSameMomentAs(changed.end)) &&
            (x.title == null || e.title == x.title));
      case _Kind.delete:
        if (!_inRange(ev, from, to)) return false;
        return !base.any((e) => _same(e, ev));
    }
  }

  /// Confirmed changes no running read can still need are let go.
  void _purgeSent() {
    final oldest = _inFlight.isEmpty ? null : _inFlight.reduce(min);
    _sentOps.removeWhere(
        (s) => s.confirmed && (oldest == null || s.afterNo < oldest));
  }

  /// Remembers which calendar the server filed events made here in (the
  /// ids of events sent from the waiting list are known only afterwards).
  void _learn(List<CalendarEvent> base) {
    if (_resolved.isEmpty) return;
    final real = _resolved.values.toSet();
    for (final e in base) {
      if (real.contains(e.id)) _learnedCalendar[e.id] = e.calendarId;
    }
  }

  // --- Overlay ------------------------------------------------------------------------

  static bool _inRange(CalendarEvent e, DateTime from, DateTime to) =>
      e.start.isBefore(to) && (e.end.isAfter(from) || !e.start.isBefore(from));

  /// Whether [e], as a server lists it, is the new event [made]: by its id,
  /// or by the id the device chose for it (Google lists the event under it;
  /// CalDAV under a link that ends with it as the resource name).
  static bool _isNew(CalendarEvent e, CalendarEvent made) {
    final nid = made.extras.newId;
    return e.id == made.id ||
        (nid != null && (e.id == nid || e.id.endsWith('/$nid.ics') || e.id.contains('/$nid.')));
  }

  /// The same event: by id, and for the occurrences of a repeating event
  /// (which may share an id) by start too.
  static bool _same(CalendarEvent a, CalendarEvent b) =>
      a.id == b.id &&
      (!(a.recurring || b.recurring) || a.start.isAtSameMomentAs(b.start));

  /// [base] as it will look once [ops] are done.
  static List<CalendarEvent> _overlay(
      List<CalendarEvent> base, Iterable<_Op> ops, DateTime from, DateTime to) {
    final out = [...base];
    for (final op in ops) {
      switch (op.kind) {
        case _Kind.create:
          final ev = op.event;
          final rule = ev.extras.repeat;
          // The server may already have it (a sent one the answer has, or
          // one whose first answer was lost).
          final ids = {ev.id, ?ev.extras.newId};
          if (rule != null && rule.isNotEmpty) {
            if (out.any((e) =>
                _isNew(e, ev) || ids.any((i) => e.id.startsWith('${i}_')))) {
              continue;
            }
            out.addAll(_occurrences(ev, rule, from, to));
          } else if (_inRange(ev, from, to) && !out.any((e) => _isNew(e, ev))) {
            out.add(ev);
          }
        case _Kind.update:
          final i = out.indexWhere((e) => _same(e, op.event));
          final changed = op.edit!.applyTo(i >= 0 ? out.removeAt(i) : op.event);
          // A change the server's answer already has (moved, so it
          // wasn't found at its old time).
          if (i < 0 && out.any((e) => _same(e, changed))) continue;
          if (_inRange(changed, from, to)) out.add(changed);
        case _Kind.delete:
          out.removeWhere((e) => _same(e, op.event));
      }
    }
    return out;
  }

  /// The occurrences of a new repeating event [e] that fall in [from, to),
  /// for the plain rules the app makes (FREQ, INTERVAL, COUNT, UNTIL).
  static List<CalendarEvent> _occurrences(
      CalendarEvent e, String rule, DateTime from, DateTime to) {
    final p = <String, String>{};
    for (final part in rule.split(';')) {
      final i = part.indexOf('=');
      if (i > 0) p[part.substring(0, i).toUpperCase()] = part.substring(i + 1);
    }
    final freq = p['FREQ']?.toUpperCase();
    if (freq == null || !const {'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'}.contains(freq)) {
      return _inRange(e, from, to) ? [e] : const [];
    }
    final n = max(1, int.tryParse(p['INTERVAL'] ?? '') ?? 1);
    final count = int.tryParse(p['COUNT'] ?? '');
    DateTime? until;
    final u = p['UNTIL'];
    if (u != null && u.length >= 8) {
      final y = int.tryParse(u.substring(0, 4)),
          m = int.tryParse(u.substring(4, 6)),
          d = int.tryParse(u.substring(6, 8));
      if (y != null && m != null && d != null) until = DateTime(y, m, d, 23, 59, 59);
    }
    DateTime shift(DateTime d, int k) => switch (freq) {
          'DAILY' => DateTime(d.year, d.month, d.day + k * n, d.hour, d.minute),
          'WEEKLY' => DateTime(d.year, d.month, d.day + 7 * k * n, d.hour, d.minute),
          'MONTHLY' => DateTime(d.year, d.month + k * n, d.day, d.hour, d.minute),
          _ => DateTime(d.year + k * n, d.month, d.day, d.hour, d.minute),
        };
    final out = <CalendarEvent>[];
    for (var i = 0; i < 2000; i++) {
      if (count != null && i >= count) break;
      final s = shift(e.start, i), en = shift(e.end, i);
      if (!s.isBefore(to)) break;
      if (until != null && s.isAfter(until)) break;
      final occ = e.copyWith(id: '${e.id}_$i', start: s, end: en, recurring: true);
      if (_inRange(occ, from, to)) out.add(occ);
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
        // Chosen here, so a create that is sent again (its first answer was
        // lost after the server stored it) still makes one event.
        final ex = EventExtras(
          reminders: extras.reminders,
          repeat: extras.repeat,
          busy: extras.busy,
          url: extras.url,
          newId: extras.newId ?? _newId(),
        );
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
              extras: ex,
              recurring: ex.repeat != null,
            );
        if ((await _queue()).isEmpty) {
          try {
            final id = await _net(() => inner.createEvent(
                title: title,
                start: start,
                end: end,
                isAllDay: isAllDay,
                description: description,
                location: location,
                calendarId: calendarId,
                attendees: attendees,
                extras: ex));
            await _sent(_Op(_Kind.create, await made(id), calendarId: calendarId));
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
        final refused = _failedFor(event);
        if (refused != null) {
          // Not saved yet: the edit goes into the entry she can still retry.
          refused.event = edit.applyTo(refused.event);
          await _persist(() => _store?.updateFailed(refused.seq, refused.toJson()));
          return;
        }
        final create = _waitingCreate(ops, event);
        if (create != null) {
          create.event = edit.applyTo(create.event);
          await _persist(() => _store?.updateOutbox(create.seq, create.toJson()));
          return;
        }
        final target = _resolve(event);
        if (ops.isEmpty) {
          try {
            await _net(() => inner.updateEvent(target,
                title: title,
                start: start,
                end: end,
                isAllDay: isAllDay,
                description: description,
                location: location,
                attendees: attendees,
                extras: extras));
            await _sent(_Op(_Kind.update, target, edit: edit));
            return;
          } on CalendarException catch (e) {
            if (!e.offline) rethrow;
          }
        }
        await _enqueue(_Op(_Kind.update, target, edit: edit));
      });

  /// From the server. A new event that hasn't been sent has all of it here;
  /// for any other, offline is an error (not a made-up answer).
  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    if (isPendingId(event.id) || isNotSavedId(event.id)) return event;
    // Offline this fails too: the list event has no repeat or reminders,
    // and showing it as if it did would be wrong. The sheet says so.
    return inner.loadDetails(event);
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) => _locked(() async {
        final ops = await _queue();
        final refused = _failedFor(event);
        if (refused != null) {
          await _dropFailed(refused);
          return;
        }
        final create = _waitingCreate(ops, event);
        if (create != null) {
          // Never sent, so there is nothing to delete on the server.
          ops.remove(create);
          await _persist(() => _store?.removeFromOutbox(create.seq));
          CalendarOutbox.instance.queued.value--;
          return;
        }
        final target = _resolve(event);
        if (ops.isEmpty) {
          try {
            await _net(() => inner.deleteEvent(target));
            await _sent(_Op(_Kind.delete, target));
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

  _Op? _failedFor(CalendarEvent e) => isNotSavedId(e.id)
      ? _failed.where((o) => o.kind == _Kind.create && o.event.id == e.id).firstOrNull
      : null;

  /// An event created offline that has been sent since: the server's id (and
  /// the calendar it was filed in, as far as a read has told).
  CalendarEvent _resolve(CalendarEvent e) {
    if (!isPendingId(e.id)) return e;
    final real = _resolved[e.id];
    if (real == null) {
      throw const CalendarException(
          'This event was already sent to the calendar. Reload and try again.');
    }
    final cal = _learnedCalendar[real];
    return _copy(e, id: real, calendarId: cal);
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

  /// The waiting changes, loaded on first use. Doesn't wait for a send in
  /// progress, so reads can use it.
  Future<List<_Op>> _queue() async {
    await _checkAccount();
    await (_loading ??= _load());
    return _ops!;
  }

  Future<void> _load() async {
    final store = _store;
    final ops = <_Op>[];
    final foreign = <_Op>[];
    var unreadable = 0;
    if (store != null) {
      try {
        final me = account();
        for (final (seq, json) in await store.loadOutbox(source)) {
          final op = _Op.fromJson(seq, json);
          if (op == null) {
            unreadable++;
          } else if (op.acct != null && me != null && op.acct != me) {
            foreign.add(op);
          } else {
            ops.add(op);
          }
        }
        for (final (seq, json) in await store.loadSent(source)) {
          final op = _Op.fromJson(seq, json);
          if (op != null) _sentOps.add(op); // afterNo 0: any read counts
        }
        for (final (seq, json) in await store.loadFailed(source)) {
          final op = _Op.fromJson(seq, json);
          if (op == null) continue;
          if (op.acct != null && me != null && op.acct != me) {
            // Made under another account: offered in the old-account flow,
            // never to Try again on this one.
            op.inFailedTable = true;
            foreign.add(op);
          } else {
            _failed.add(op);
          }
        }
      } catch (e) {
        _dbFailed(e);
      }
    }
    _ops = ops;
    _foreign = foreign;
    CalendarOutbox.instance.queued.value += ops.length;
    if (ops.isNotEmpty) _startRetry();
    for (final f in [..._failed]) {
      await _reportFailed(f);
    }
    _reportForeign();
    if (unreadable > 0) {
      ProblemCenter.instance.report(Problem(
        id: 'calendar:unreadable:$source',
        source: 'calendar',
        message: unreadable == 1
            ? tr('1 waiting calendar change could not be read. It was left alone.')
            : tr('{n} waiting calendar changes could not be read. They were left alone.',
                {'n': unreadable}),
      ));
    }
  }

  String? _knownAccount;
  var _accountChecked = false;
  Future<void>? _checking;

  Future<void> _checkAccount() {
    if (_accountChecked && account() == _knownAccount) return Future.value();
    return _checking = (_checking ?? Future.value()).then((_) => _doCheck());
  }

  Future<void> _doCheck() async {
    final now = account();
    if (_accountChecked && now == _knownAccount) return;
    final p = await SharedPreferences.getInstance();
    final key = 'calendar_cache_account_$source';
    if (p.getString(key) != now) {
      // Another account (or none): its events are not ours. Its waiting
      // changes are, though: her work, kept until she says where they go.
      try {
        await _store?.clearCalendarCache(source);
      } catch (e) {
        _dbFailed(e);
      }
      await p.remove(_calendarsKey);
      if (_ops != null) CalendarOutbox.instance.queued.value -= _ops!.length;
      _ops = null;
      _loading = null;
      _sentOps.clear();
      _failed.clear();
      _foreign = [];
      _resolved.clear();
      _learnedCalendar.clear();
      now == null ? await p.remove(key) : await p.setString(key, now);
    }
    _knownAccount = now;
    _accountChecked = true;
  }

  Future<void> _enqueue(_Op op) async {
    final store = _store;
    op.acct = account();
    op.seq = store == null ? ++_memSeq : await store.addToOutbox(source, op.toJson());
    (await _queue()).add(op);
    CalendarOutbox.instance.queued.value++;
    _startRetry();
  }

  /// Whether waiting changes are sent again by themselves. Off in the
  /// background task, which only reads: the app alone sends the outbox.
  static bool sendsWaiting = true;

  void _startRetry() {
    if (!sendsWaiting) return;
    _retry ??= Timer.periodic(retryEvery, (_) => flush());
  }

  /// Sends the waiting changes, oldest first, until the server can't be
  /// reached. A change the server refuses is kept in the list of changes
  /// that could not be saved, and reported.
  Future<void> flush() => _locked(() async {
        final ops = await _queue();
        var changed = false;
        while (ops.isNotEmpty) {
          final op = ops.first;
          // The account changed (a read noticed): these are not for it.
          final me = account();
          if (!identical(_ops, ops) || (op.acct != null && me != null && op.acct != me)) {
            break;
          }
          try {
            await _net(() => _send(op));
          } on CalendarException catch (e) {
            if (e.offline) break;
            if (op.kind == _Kind.delete && _isGone(e)) {
              // Already deleted (the first answer was lost): done.
              await _sent(op);
            } else {
              await _fail(op, e.message);
            }
          } catch (e) {
            await _fail(op, '$e');
          }
          ops.removeAt(0);
          await _persist(() => _store?.removeFromOutbox(op.seq));
          if (identical(_ops, ops)) {
            CalendarOutbox.instance.queued.value--;
          } else {
            // The account changed meanwhile and its list was loaded again,
            // with this one in it; it is done.
            _foreign.removeWhere((o) => o.seq == op.seq && !o.inFailedTable);
            _reportForeign();
          }
          changed = true;
        }
        if (ops.isEmpty) {
          _retry?.cancel();
          _retry = null;
        }
        if (changed) CalendarOutbox.instance.sent.value++;
      });

  /// A delete answered "not found" or "gone" (404, 410): the event is not
  /// there, which is what was wanted. Providers should simply return in that
  /// case; this catches those that throw their server's message.
  static bool _isGone(CalendarException e) =>
      RegExp(r'(?:\(|said )(404|410)\b').hasMatch('$e');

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
        await _sent(_Op(_Kind.create, _copy(e, id: id), calendarId: op.calendarId));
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
        await _sent(_Op(_Kind.update, e, edit: x));
      case _Kind.delete:
        await inner.deleteEvent(e);
        await _sent(_Op(_Kind.delete, e));
    }
  }

  // --- Changes the server refused ------------------------------------------------

  String _failedId(_Op op) => 'calendar:failed:$source:${op.seq}';

  Future<void> _fail(_Op op, String why) async {
    debugPrint('Calendar change refused: $why');
    final f = _Op(op.kind, op.event, calendarId: op.calendarId, edit: op.edit)
      ..acct = op.acct
      ..why = why;
    if (op.kind == _Kind.create) {
      // Still shown, as not saved.
      f.event = op.event.copyWith(id: '$notSavedPrefix$source:${_random()}');
    }
    final store = _store;
    f.seq = ++_memSeq + 1000000;
    await _persist(() async {
      if (store != null) f.seq = await store.addFailed(source, f.toJson());
    });
    _failed.add(f);
    await _reportFailed(f);
  }

  /// The lasting entry for a refused change: Try again, Discard (asks once
  /// more), and for a new event Save to another calendar. With [confirm] it
  /// asks whether she really wants it gone.
  Future<void> _reportFailed(_Op f, {bool confirm = false}) async {
    final id = _failedId(f);
    final title = f.edit?.title ?? f.event.title;
    final isCreate = f.kind == _Kind.create;
    final other = isCreate ? await _otherCalendar(f) : null;
    final center = ProblemCenter.instance;
    // (Gone meanwhile: nothing to show.)
    if (!_failed.contains(f)) return;
    if (confirm) {
      center.report(Problem(
        id: id,
        source: 'calendar',
        message: tr('Really discard "{title}"? It cannot be brought back.', {'title': title}),
        detail: f.why,
        actionLabel: tr('Keep it'),
        action: () async => _reportFailed(f),
        extraActions: [
          ProblemAction(tr('Yes, discard it'), () => CalendarOutbox.instance.discardFailed(id)),
        ],
        dismissible: false,
      ));
      return;
    }
    center.report(Problem(
      id: id,
      source: 'calendar',
      message: tr('"{title}" could not be saved to your calendar: {error}',
          {'title': title, 'error': f.why ?? ''}),
      detail: f.why,
      actionLabel: tr('Try again'),
      action: () => CalendarOutbox.instance.retryFailed(id),
      extraActions: [
        if (other != null)
          ProblemAction(tr('Save to another calendar'),
              () => CalendarOutbox.instance.moveFailed(id, other)),
        ProblemAction(isCreate ? tr('Discard this event') : tr('Discard this change'),
            () async => _reportFailed(f, confirm: true)),
      ],
      dismissible: false,
    ));
  }

  /// A calendar of this account a refused new event could go to instead:
  /// the account's own (primary) one, else the first other one she may
  /// change, as far as the saved calendar list tells. Null when none.
  Future<String?> _otherCalendar(_Op f) async {
    final saved = (await SharedPreferences.getInstance()).getString(_calendarsKey);
    if (saved == null) return null;
    final refused = f.calendarId ?? f.event.calendarId;
    final writable = [
      for (final m in jsonDecode(saved) as List)
        if ((m as Map)['ro'] != true && m['id'] != refused) m['id'] as String,
    ];
    if (writable.isEmpty) return null;
    final own = '$idPrefix${account()}';
    return writable.contains(own) ? own : writable.first;
  }

  _Op? _failedById(String id) =>
      _failed.where((f) => _failedId(f) == id).firstOrNull;

  Future<void> _dropFailed(_Op f) async {
    _failed.remove(f);
    ProblemCenter.instance.clear(_failedId(f));
    await _persist(() => _store?.removeFailed(f.seq));
  }

  /// Sends a refused change again, as a new waiting change. Returns whether
  /// [id] was one of this account's.
  Future<bool> retryFailed(String id) async {
    await _queue();
    final f = _failedById(id);
    if (f == null) return false;
    await _requeue(f, f.calendarId);
    return true;
  }

  Future<bool> discardFailed(String id) async {
    await _queue();
    final f = _failedById(id);
    if (f == null) return false;
    await _dropFailed(f);
    CalendarOutbox.instance.sent.value++;
    return true;
  }

  /// Files a refused new event in [calendarId] and sends it again.
  Future<bool> moveFailed(String id, String calendarId) async {
    await _queue();
    final f = _failedById(id);
    if (f == null) return false;
    if (f.kind != _Kind.create) {
      await _requeue(f, f.calendarId);
      return true;
    }
    await _requeue(f, calendarId);
    return true;
  }

  Future<void> _requeue(_Op f, String? calendarId) async {
    var event = f.event;
    if (f.kind == _Kind.create) {
      event = _copy(event, id: '$pendingPrefix$source:${_random()}', calendarId: calendarId);
    }
    final op = _Op(f.kind, event, calendarId: calendarId, edit: f.edit);
    // Only once it is safely waiting does the refused entry go.
    await _locked(() => _enqueue(op));
    await _dropFailed(f);
    CalendarOutbox.instance.sent.value++;
    await flush();
  }

  // --- Changes made under another account ----------------------------------------

  void _reportForeign({bool confirm = false}) {
    final id = 'calendar:old-account:$source';
    if (_foreign.isEmpty) {
      ProblemCenter.instance.clear(id);
      return;
    }
    final n = _foreign.length;
    if (confirm) {
      ProblemCenter.instance.report(Problem(
        id: id,
        source: 'calendar',
        message: n == 1
            ? tr('Really discard 1 waiting change? It cannot be brought back.')
            : tr('Really discard {n} waiting changes? They cannot be brought back.',
                {'n': n}),
        actionLabel: tr('Keep them'),
        action: () async => _reportForeign(),
        extraActions: [
          ProblemAction(tr('Yes, discard them'),
              () => CalendarOutbox.instance.discardOldAccountChanges(source)),
        ],
        dismissible: false,
      ));
      return;
    }
    ProblemCenter.instance.report(Problem(
      id: id,
      source: 'calendar',
      message: n == 1
          ? tr('1 calendar change made with your previous account is still waiting.')
          : tr('{n} calendar changes made with your previous account are still waiting.',
              {'n': n}),
      actionLabel: tr('Send to the new account'),
      action: () => CalendarOutbox.instance.sendOldAccountChanges(source),
      extraActions: [
        ProblemAction(tr('Discard them'), () async => _reportForeign(confirm: true)),
      ],
      dismissible: false,
    ));
  }

  /// New events of the previous account go to the account now signed in;
  /// edits and deletions of its events can't, and are dropped.
  Future<void> sendOldAccountChanges() async {
    await _queue();
    // Each one leaves the list only after its new copy is safely waiting.
    try {
      for (final op in [..._foreign]) {
        if (op.kind == _Kind.create) {
          final event = _copy(op.event,
              id: '$pendingPrefix$source:${_random()}', calendarId: await _likelyDefault());
          await _locked(() => _enqueue(_Op(_Kind.create, event)));
        }
        _foreign.remove(op);
        await _removeRow(op);
      }
    } finally {
      _reportForeign();
    }
    CalendarOutbox.instance.sent.value++;
    await flush();
  }

  Future<void> discardOldAccountChanges() async {
    await _queue();
    final list = _foreign;
    _foreign = [];
    for (final op in list) {
      await _removeRow(op);
    }
    _reportForeign();
  }

  /// Stops retrying (tests).
  void dispose() {
    _retry?.cancel();
    _retry = null;
    _reached.remove(source);
    CalendarOutbox.instance._unregister(this);
  }

  static String _random() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// An id for a new event that Google (base32hex: a-v and 0-9, 5 to 1024
  /// characters) and CalDAV (as a UID) both accept.
  static String _newId() {
    const digits = '0123456789abcdefghijklmnopqrstuv';
    final r = Random.secure();
    return List.generate(26, (_) => digits[r.nextInt(32)]).join();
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

  /// This change, then [n] on top of it.
  _Edit then(_Edit n) => _Edit(
        title: n.title ?? title,
        start: n.start ?? start,
        end: n.end ?? end,
        isAllDay: n.isAllDay ?? isAllDay,
        description: n.description ?? description,
        location: n.location ?? location,
        attendees: n.attendees ?? attendees,
        extras: n.extras == null
            ? extras
            : EventExtras(
                reminders: n.extras!.reminders ?? extras?.reminders,
                repeat: n.extras!.repeat ?? extras?.repeat,
                busy: n.extras!.busy ?? extras?.busy,
                url: n.extras!.url ?? extras?.url,
              ),
      );

  /// [allDay]: whether the event is an all-day one, whose times stay on
  /// their day in any time zone; other times are stored as instants.
  Map<String, Object?> toJson(bool allDay) => {
        't': ?title,
        's': ?(start == null ? null : _stamp(start!, allDay)),
        'e': ?(end == null ? null : _stamp(end!, allDay)),
        'ad': ?isAllDay,
        'd': ?description,
        'l': ?location,
        'p': ?_peopleToJson(attendees),
        if (extras != null) 'x': extras!.toJson(),
      };

  static _Edit fromJson(Map<String, dynamic> m) => _Edit(
        title: m['t'] as String?,
        start: m['s'] == null ? null : _unstamp(m['s'] as String),
        end: m['e'] == null ? null : _unstamp(m['e'] as String),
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
  String? calendarId;
  _Edit? edit;

  /// Who was signed in when the change was made.
  String? acct;

  /// Why the server refused it (a refused change).
  String? why;

  /// When it reached the server (a sent change).
  DateTime? sentAt;

  // Not stored: reads numbered up to this started before the change was
  // done, so their answers can't be trusted to have it; and whether a read
  // has brought it back since.
  int afterNo = 0;
  bool confirmed = false;

  /// Not stored: its row is in the failed table, not the outbox.
  bool inFailedTable = false;

  String toJson() => jsonEncode({
        'k': kind.name,
        'ev': _eventToJson(event),
        'cal': ?calendarId,
        if (edit != null) 'x': edit!.toJson(edit!.isAllDay ?? event.isAllDay),
        'acct': ?acct,
        'why': ?why,
        'at': ?sentAt?.millisecondsSinceEpoch,
      });

  static _Op? fromJson(int seq, String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return _Op(
        _Kind.values.byName(m['k'] as String),
        _eventFromJson(m['ev'] as Map<String, dynamic>),
        calendarId: m['cal'] as String?,
        edit: m['x'] == null ? null : _Edit.fromJson(m['x'] as Map<String, dynamic>),
      )
        ..seq = seq
        ..acct = m['acct'] as String?
        ..why = m['why'] as String?
        ..sentAt = m['at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((m['at'] as num).toInt());
    } catch (e) {
      debugPrint('Unreadable calendar change skipped: ');
      return null;
    }
  }
}

CalendarEvent _copy(CalendarEvent e, {required String id, String? calendarId}) =>
    calendarId == null || calendarId == e.calendarId
        ? e.copyWith(id: id)
        : CalendarEvent(
            id: id,
            calendarId: calendarId,
            title: e.title,
            start: e.start,
            end: e.end,
            isAllDay: e.isAllDay,
            description: e.description,
            location: e.location,
            attendees: e.attendees,
            extras: e.extras,
            recurring: e.recurring,
            canChangeRepeat: e.canChangeRepeat,
            canChangeOccurrence: e.canChangeOccurrence,
          );

// Timed events are stored as instants (UTC), so one waiting to be sent
// doesn't move when the device's time zone changes; all-day ones as local
// dates, so they stay on their day. Older rows have local times without an
// offset: they are read as local.
String _stamp(DateTime d, bool allDay) =>
    allDay ? d.toIso8601String() : d.toUtc().toIso8601String();

DateTime _unstamp(String s) {
  final d = DateTime.parse(s);
  return d.isUtc ? d.toLocal() : d;
}

Map<String, Object?> _eventToJson(CalendarEvent e) => {
      'id': e.id,
      'cal': e.calendarId,
      't': e.title,
      's': _stamp(e.start, e.isAllDay),
      'e': _stamp(e.end, e.isAllDay),
      if (e.isAllDay) 'ad': true,
      'd': ?e.description,
      'l': ?e.location,
      if (e.attendees.isNotEmpty) 'p': _peopleToJson(e.attendees),
      if (!e.extras.isEmpty || e.extras.newId != null) 'x': e.extras.toJson(),
      if (e.recurring) 'rec': true,
      if (!e.canChangeRepeat) 'norep': true,
      if (!e.canChangeOccurrence) 'noocc': true,
    };

CalendarEvent _eventFromJson(Map<String, dynamic> m) => CalendarEvent(
      id: m['id'] as String,
      calendarId: m['cal'] as String,
      title: m['t'] as String,
      start: _unstamp(m['s'] as String),
      end: _unstamp(m['e'] as String),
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
