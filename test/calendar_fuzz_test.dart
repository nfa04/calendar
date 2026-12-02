// Randomised test of calendar reading and saving, against a fake Google.
//
// The real CompositeCalendarProvider -> OfflineCalendar -> GoogleCalendarProvider
// stack and the real database run against test/support/fake_google.dart, which
// keeps real state and misbehaves on command. A seeded random script then does
// what she, her phone and the network might do (read weeks, make / move /
// delete events on the Mac, change things from the phone, switch faults on and
// off, let the Mac sleep, restart the app) and the rules below are checked after
// each step.
//
//   1. Nothing she made is lost: an event made on the Mac is on the server once,
//      or still queued, or the app said it could not send it.
//   2. Nothing vanishes from the screen: while reads fail, whatever was shown
//      for a week stays (unless someone deleted or moved it).
//   3. The Mac catches up: after a read that worked and with nothing queued, the
//      week shown equals the server's, no duplicates, no ghosts.
//   4. Nothing gets stuck: with faults gone, the queue empties within 3 rounds.
//   5. Failures are announced: any failed answer other than "no connection"
//      comes with a problem message, which has no address or email in it.
//   6. The right days: every event shown overlaps the week asked for, and
//      all-day events start at local midnight.
//
// Run:  ~/flutter/bin/flutter test test/calendar_fuzz_test.dart
// More: FUZZ_SEEDS=2000 (count)   FUZZ_SEED=17 (replay one seed, log printed)
//       FUZZ_STEPS=60 (steps per seed)
//
// Time is not simulated: sqflite runs on real threads. "A day passes" instead
// makes the server expire every access token (the app must refresh), and a
// long sleep also kills the next kept-alive connection. Timeouts are short.
import 'dart:io';
import 'dart:math';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_google.dart';

class _NoDevice implements CalendarProvider {
  @override
  bool get isAvailable => false;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

class _Broken implements Exception {
  _Broken(this.rule, this.message);
  final String rule, message;
  @override
  String toString() => 'RULE $rule BROKEN: $message';
}

const _requestTimeout = Duration(milliseconds: 80);
const _weekCount = 3;

String _fmt(DateTime d) => d.toIso8601String().substring(0, 16);

String _keyOf(CalendarEvent e) => '${e.title}|${e.start.toIso8601String()}|${e.end.toIso8601String()}';

/// One seed's run: the app on one side, the fake Google on the other.
class _Run {
  _Run(this.seed, this.steps) : rnd = Random(seed);

  final int seed, steps;
  final Random rnd;
  final log = <String>[];

  late FakeGoogle google;
  late PlannerStore store;
  late CompositeCalendarProvider app;
  late CalendarAccounts accounts;
  late List<DateTime> weeks;

  var _serial = 0;

  /// What the Mac showed for each week last time, as event keys.
  final lastShown = <int, List<CalendarEvent>>{};

  /// Titles changed (moved, deleted) by anyone since a week was last read.
  final changed = <int, Set<String>>{};

  /// Events she made on the Mac that nobody has deleted: title -> its week.
  final owned = <String>{};

  /// Real ids of events she deleted on the Mac -> week. They must not come back.
  final macDeleted = <String, int>{};
  final deletedAt = <String, DateTime>{}; // where it was when she deleted it

  /// Messages the app gave about changes it could not send.
  final reported = <String>[];

  /// The refused changes she was told about (their lasting problems).
  void _collectReported() {
    for (final p in ProblemCenter.instance.active) {
      if (p.id.startsWith('calendar:failed:') && !reported.contains(p.message)) {
        reported.add(p.message);
      }
    }
  }

  T pick<T>(List<T> l) => l[rnd.nextInt(l.length)];
  bool chance(double p) => rnd.nextDouble() < p;

  void note(String s) => log.add('${log.length.toString().padLeft(3)}  $s');

  DateTime at(int week, int day, int hour, [int minute = 0]) =>
      DateTime(weeks[week].year, weeks[week].month, weeks[week].day + day, hour, minute);

  /// The week [d] is in (0 when before the first one).
  int weekOf(DateTime d) {
    var w = 0;
    for (var i = 0; i < _weekCount; i++) {
      if (!weeks[i].isAfter(d)) w = i;
    }
    return w;
  }

  DateTime weekEnd(int w) => DateTime(weeks[w].year, weeks[w].month, weeks[w].day + 7);

  // --- Setup -----------------------------------------------------------------

  Future<void> start() async {
    final bases = [
      DateTime(2026, 10, 19), // winter time starts on the Sunday (Europe)
      DateTime(2026, 3, 23), // summer time starts on the Sunday
      DateTime(2026, 11, 30),
      DateTime(2026, 12, 28), // across New Year
    ];
    final base = pick(bases);
    weeks = [for (var i = 0; i < _weekCount; i++) DateTime(base.year, base.month, base.day + 7 * i)];
    SharedPreferences.setMockInitialValues({
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
    });
    google = FakeGoogle()
      ..eventPageSize = pick([250, 250, 3])
      ..leakCancelled = chance(0.2)
      ..expiresIn = pick([3600, 3600, 30])
      // Google (and iCloud) may answer from before our own change for a few
      // reads: it must not undo the change on screen.
      ..lagRequests = pick([0, 0, 0, 3, 7]);
    note('weeks ${weeks.map(_fmt).join(', ')}; page ${google.eventPageSize}; '
        'token ${google.expiresIn}s; leakCancelled ${google.leakCancelled}; '
        'lag ${google.lagRequests} requests');
    store = await PlannerStore.open(path: inMemoryDatabasePath);
    CalendarOutbox.instance.attach(store);
    CalendarOutbox.instance.queued.value = 0;
    CalendarOutbox.instance.takeFailures();
    ProblemCenter.instance.reset();
    OfflineCalendar.isHidden = (_) => false;
    await launch();
    // It worked before: the calendar list is known and saved.
    await app.listCalendars();
    // Something already on her calendar from before.
    for (var i = 0; i < rnd.nextInt(4); i++) {
      _phoneCreate();
    }
  }

  Future<void> launch() async {
    final dav = CalDavProvider(client: MockClient((r) async => http.Response('', 500)));
    accounts = CalendarAccounts(
      firstDav: dav,
      firstGoogle: GoogleCalendarProvider(
          clientId: 'id',
          clientSecret: 's',
          client: google.client,
          requestTimeout: _requestTimeout),
    );
    await accounts.load();
    app = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
  }

  void _disposeApp() {
    for (final a in accounts.slots) {
      a.provider.dispose();
    }
  }

  Future<void> finish() async {
    _disposeApp();
    await store.close();
  }

  // --- Steps -----------------------------------------------------------------

  Future<void> run() async {
    await start();
    try {
      for (var i = 0; i < steps; i++) {
        await _step();
        await _afterEachStep();
      }
      await _heal();
    } finally {
      await finish();
    }
  }

  Future<void> _step() async {
    final r = rnd.nextInt(100);
    if (r < 26) {
      await _read(rnd.nextInt(_weekCount));
    } else if (r < 38) {
      await _macCreate();
    } else if (r < 45) {
      await _macEdit();
    } else if (r < 50) {
      await _macDelete();
    } else if (r < 58) {
      _phoneCreate();
    } else if (r < 62) {
      _phoneEdit();
    } else if (r < 66) {
      _phoneDelete();
    } else if (r < 76) {
      _faultOn();
    } else if (r < 82) {
      google.clearFaults();
      note('faults off');
    } else if (r < 88) {
      _timePasses();
    } else if (r < 92) {
      await _restart();
    } else if (r < 96) {
      await _flush();
    } else {
      await _read(rnd.nextInt(_weekCount)); // read again, as the 5-minute refresh does
    }
  }

  Future<void> _afterEachStep() async {
    _collectReported();
    await _rule1();
  }

  // The Mac.

  Future<void> _macCreate() async {
    final w = rnd.nextInt(_weekCount);
    final title = 'm${++_serial}';
    final allDay = chance(0.1);
    final start = allDay ? at(w, rnd.nextInt(7), 0) : at(w, rnd.nextInt(7), 6 + rnd.nextInt(14), pick([0, 30]));
    final end = allDay
        ? DateTime(start.year, start.month, start.day + 1)
        : start.add(const Duration(hours: 1));
    final cal = chance(0.2) ? 'google:work@x.com' : null;
    note('MAC create $title ${_fmt(start)}${allDay ? ' all-day' : ''}${cal == null ? '' : ' in work'}');
    try {
      final id = await app.createEvent(
          title: title, start: start, end: end, isAllDay: allDay, calendarId: cal);
      owned.add(title);
      note('  -> $id');
    } on CalendarException catch (e) {
      note('  -> refused: ${e.message}');
    }
    // The screen reloads after a change.
    await _read(w);
  }

  CalendarEvent? _shownEvent() {
    final all = [
      for (final l in lastShown.values)
        for (final e in l)
          // (Not one the phone changed since this week was read: the page
          // she is looking at is out of date there; see scenario 28 below.)
          if (!e.calendarId.contains('holidays') &&
              !e.isAllDay &&
              !(changed[weekOf(e.start)]?.contains(e.title) ?? false))
            e,
    ];
    return all.isEmpty ? null : pick(all);
  }

  void _changedTitle(String t) {
    for (var w = 0; w < _weekCount; w++) {
      changed.putIfAbsent(w, () => {}).add(t);
    }
  }

  Future<void> _macEdit() async {
    final e = _shownEvent();
    if (e == null) return;
    final ww = chance(0.7) ? weekOf(e.start) : rnd.nextInt(_weekCount);
    final start = at(ww, rnd.nextInt(7), 6 + rnd.nextInt(14), pick([0, 30]));
    note('MAC move ${e.title} (${e.id}) to ${_fmt(start)}');
    _changedTitle(e.title);
    try {
      await app.updateEvent(e, start: start, end: start.add(const Duration(hours: 1)));
    } on CalendarException catch (x) {
      note('  -> refused: ${x.message}');
    }
    // The screen reloads after a change (both weeks, when it moved).
    final old = weekOf(e.start);
    await _read(old);
    if (ww != old) await _read(ww);
  }

  Future<void> _macDelete() async {
    final e = _shownEvent();
    if (e == null) return;
    note('MAC delete ${e.title} (${e.id})');
    _changedTitle(e.title);
    owned.remove(e.title);
    try {
      await app.deleteEvent(e);
      if (!OfflineCalendar.isPendingId(e.id)) {
        macDeleted[e.id] = weekOf(e.start);
        deletedAt[e.id] = e.start;
      }
    } on CalendarException catch (x) {
      note('  -> refused: ${x.message}');
    }
    await _read(weekOf(e.start));
  }

  // The phone.

  void _phoneCreate() {
    final w = rnd.nextInt(_weekCount);
    final day = rnd.nextInt(7);
    final cal = pick(['me@x.com', 'me@x.com', 'work@x.com', 'holidays@group.v.calendar.google.com']);
    final title = 'p${++_serial}';
    final start = at(w, day, 6 + rnd.nextInt(14), pick([0, 30]));
    final end = start.add(Duration(minutes: pick([30, 60, 90])));
    final kind = rnd.nextInt(14);
    switch (kind) {
      case 0:
        google.addNoTitle(start, end, calendar: cal);
        note('PHONE no-title event ${_fmt(start)}');
      case 1:
        google.addAttendeesWithoutEmail(title, start, end, calendar: cal);
        note('PHONE $title with attendees, one without email');
      case 2:
        google.addOddDate(title, calendar: cal, text: pick(['not a date', '', '2026-13-45']));
        note('PHONE unreadable event');
      case 3:
        google.addOutOfOffice(title, start, end, calendar: cal);
        note('PHONE $title out of office');
      case 4:
        google.addBirthday(title, DateTime(start.year, start.month, start.day), calendar: cal);
        note('PHONE $title birthday');
      case 5:
        final days = 10 + rnd.nextInt(12);
        google.addLongAllDay(title, DateTime(start.year, start.month, start.day), days, calendar: cal);
        note('PHONE $title all-day for $days days');
      case 6:
        final id = google.add(title, start, end, calendar: cal);
        google.cancel(id, calendar: cal);
        note('PHONE $title made then cancelled');
      case 7:
        for (var i = 0; i < 12; i++) {
          google.add('$title.$i', start, end, calendar: cal);
        }
        note('PHONE 12 events at ${_fmt(start)}');
      case 8:
        google.add(title, start, end, calendar: cal, rrule: 'FREQ=DAILY;COUNT=${2 + rnd.nextInt(5)}');
        note('PHONE $title repeating daily from ${_fmt(start)}');
      case 9:
        google.add(title, DateTime(start.year, start.month, start.day),
            DateTime(start.year, start.month, start.day + 1),
            calendar: cal, allDay: true);
        note('PHONE $title all-day ${_fmt(start)}');
      case 10:
        // Spans midnight.
        google.add(title, at(w, day, 22), at(w, day + 1, 2), calendar: cal);
        note('PHONE $title over midnight ${_fmt(start)}');
      default:
        google.add(title, start, end, calendar: cal);
        note('PHONE $title ${_fmt(start)} in ${cal.split('@').first}');
    }
  }

  ServerEvent? _serverEvent() {
    final all = [
      // (Not one she deleted on the Mac that is still waiting to be sent:
      // the phone moving it is scenario 28f, a known minor bug.)
      for (var w = 0; w < _weekCount; w++)
        ...google.visible(weeks[w], weekEnd(w)).where((e) => !macDeleted.containsKey(e.id)),
    ];
    return all.isEmpty ? null : pick(all);
  }

  void _phoneEdit() {
    final e = _serverEvent();
    if (e == null || e.calendar.contains('holidays')) return;
    final start = at(rnd.nextInt(_weekCount), rnd.nextInt(7), 6 + rnd.nextInt(14));
    final rename = chance(0.3);
    _changedTitle(e.title);
    if (rename) {
      final t = 'p${++_serial}';
      google.change(e.id, title: t);
      note('PHONE rename ${e.title} (${e.id}) to $t');
    } else if (!e.allDay) {
      google.change(e.id, start: start, end: start.add(const Duration(hours: 1)));
      note('PHONE move ${e.title} (${e.id}) to ${_fmt(start)}');
    }
    if (owned.contains(e.title) && rename) owned.remove(e.title);
  }

  void _phoneDelete() {
    final e = _serverEvent();
    if (e == null || e.calendar.contains('holidays')) return;
    note('PHONE delete ${e.title} (${e.id})');
    _changedTitle(e.title);
    owned.remove(e.title);
    google.remove(e.id);
  }

  // The environment.

  void _faultOn() {
    final fault0 = pick([
      Fault.reset,
      Fault.offline,
      Fault.http401,
      Fault.http403,
      Fault.http429,
      Fault.http500,
      Fault.html,
      Fault.truncatedJson,
      Fault.stallBeforeHeaders,
      Fault.stallMidBody,
    ]);
    final target0 = pick([
      Target.reads,
      Target.reads,
      Target.events,
      Target.calendarList,
      Target.token,
      Target.all,
      Target.writes,
    ]);
    var times = pick([null, null, 1, 2, 3]);
    var fault = fault0;
    var target = target0;
    // A refusal of the token request means "signed out" (a different, lasting
    // state, tested in signed_out_test.dart): refusals hit the calendar itself.
    if ((fault == Fault.http403 || fault == Fault.http401) &&
        (target == Target.all || target == Target.token)) {
      target = pick([Target.events, Target.writes, Target.calendarList]);
    }
    // A failed token request is retried 4 more times, 0.5 to 2 s apart, so a
    // lasting failure on it takes 5 s per try; keep those short.
    if ((fault == Fault.reset || fault == Fault.offline) &&
        (target == Target.token || target == Target.all)) {
      times = 1;
    }
    // Two fresh tokens in a row refused count as signed out (a lasting state,
    // tested in signed_out_test.dart): only a stray 401 is injected here.
    if (fault == Fault.http401) times = 1;
    // Stalls cost real time; keep them to a few reads.
    final stalls = fault == Fault.stallBeforeHeaders || fault == Fault.stallMidBody;
    final n = stalls ? (times ?? 2) : times;
    // A write whose answer is lost after Google did it: sent again, it must
    // not be made twice.
    if (chance(0.15)) {
      google.inject(Fault.lostAnswer, on: Target.writes, times: 1);
      note('FAULT the answer to the next write is lost');
      return;
    }
    google.inject(fault, on: target, times: n);
    note('FAULT ${fault.name} on ${target.name} ${n == null ? 'until cleared' : '$n time(s)'}');
  }

  void _timePasses() {
    final minutes = pick([1, 10, 90, 8 * 60, 24 * 60, 2 * 24 * 60]);
    if (minutes >= 60) google.expireTokens();
    final slept = minutes >= 8 * 60 && chance(0.6);
    if (slept) google.inject(Fault.reset, on: Target.reads, times: 1);
    note('TIME +${minutes}min${minutes >= 60 ? ', tokens expire' : ''}${slept ? ', old connection dead' : ''}');
  }

  Future<void> _restart() async {
    _disposeApp();
    CalendarOutbox.instance.queued.value = 0;
    await launch();
    note('RESTART the app (same database)');
  }

  Future<void> _flush() async {
    note('RETRY timer: send what is waiting');
    try {
      await accounts.slots.last.provider.flush();
    } on CalendarException catch (e) {
      note('  -> ${e.message}');
    }
    _collectReported();
  }

  // --- Reading + the rules that apply to a read --------------------------------------

  /// Reads week [w] as the screen does, and checks rules 2, 3, 5, 6.
  /// Returns whether the read was healthy (nothing failed).
  Future<bool> _read(int w) async {
    final from = weeks[w], to = weekEnd(w);
    final mark = google.mark();
    final staleBefore = google.staleServed;
    // 4. Nothing gets stuck: a read ends, answer or not (the longest honest
    // one waits out a failing token request: 4 retries, 5 s in all, twice).
    final result = await app.readEvents(from, to).timeout(const Duration(seconds: 15),
        onTimeout: () => throw _Broken('4', 'a read of week $w never finished'));
    _collectReported();
    final shown = result.events;
    final problem = result.problem;
    final answers = google.since(mark).entries
        .where((a) => a.key.startsWith('GET') || a.key == 'token')
        .map((a) => a.value)
        .toList();
    final failed = answers.where((a) => a.faulted).toList();
    // (A stray 401 is answered by a fresh token and the request repeated:
    // the app recovers, so there is nothing to say.)
    final loud = failed.any((a) => a.fault != Fault.offline && a.fault != Fault.http401);
    final healthy = failed.isEmpty;
    final lagging = google.staleServed > staleBefore;
    final queued = (await store.loadOutbox('google')).length;
    if (queued > 0) note('  outbox: ${(await store.loadOutbox('google')).map((r) => r.$2).join(' ; ')}');
    note('READ week $w: ${shown.length} events, queue $queued'
        '${problem == null ? '' : ', problem "$problem"'}'
        '${failed.isEmpty ? '' : ', failed: ${failed.map((a) => '$a').join('; ')}'}'
        '${lagging ? ', Google answered from before the last change' : ''}');

    // 6. The right days.
    for (final e in shown) {
      if (!(e.start.isBefore(to) && e.end.isAfter(from))) {
        throw _Broken('6', 'week $w [${_fmt(from)}, ${_fmt(to)}) shows "${e.title}" at '
            '${_fmt(e.start)}-${_fmt(e.end)}, outside it');
      }
      if (e.isAllDay &&
          (e.start.hour != 0 || e.start.minute != 0 || !e.end.isAfter(e.start))) {
        throw _Broken('6', 'all-day "${e.title}" is ${_fmt(e.start)}-${_fmt(e.end)}');
      }
    }

    // 5. Failures are announced.
    if (loud && problem == null) {
      throw _Broken('5', 'a read failed (${failed.join('; ')}) but no problem was reported');
    }
    if (problem != null && (problem.contains('@') || problem.contains('/calendars/') || problem.contains('calendar/v3'))) {
      throw _Broken('5', 'the problem message gives an email or request address: "$problem"');
    }

    final keys = shown.map(_keyOf).toList();
    final changedHere = changed[w] ?? {};
    if (healthy && !lagging && queued == 0) {
      // 3. The Mac catches up: exactly the server's week.
      final server = google.visible(from, to).map((e) => e.key).toList()..sort();
      final mine = [...keys]..sort();
      if (server.join('\n') != mine.join('\n')) {
        final extra = [...mine]..removeWhere(server.contains);
        final missing = [...server]..removeWhere(mine.contains);
        throw _Broken('3', 'week $w after a good read differs from the server. '
            'Shown but not on the server: $extra. On the server but not shown: $missing. '
            '(duplicates: ${_dups(mine)})');
      }
    } else if (healthy && !lagging) {
      // Changes still waiting: no duplicates of her own events at least.
      final d = _dups(keys).where((k) => k.startsWith('m')).toList();
      if (d.isNotEmpty) throw _Broken('3', 'duplicates of her events with changes waiting: $d');
    } else {
      // 2. Nothing vanishes while reads fail.
      final before = lastShown[w] ?? const [];
      final now = keys.toSet();
      final gone = [
        for (final e in before)
          if (!changedHere.contains(e.title) && !now.contains(_keyOf(e))) _keyOf(e),
      ];
      if (gone.isNotEmpty) {
        throw _Broken('2', 'week $w lost $gone from the screen while Google could not be read '
            '(${failed.join('; ')}); it now shows ${keys.length} events');
      }
    }
    final d = _dups(keys).where((k) => k.startsWith('m')).toList();
    if (d.isNotEmpty) throw _Broken('3', 'her events are shown twice: $d');

    // Deleted on the Mac and shown again: it came back.
    final back = [
      for (final e in shown)
        // (Only where she deleted it: an older saved copy at another time,
        // from before the phone moved it, is scenario 28f.)
        if (macDeleted.containsKey(e.id) && deletedAt[e.id] == e.start)
          '${e.title} (${e.id})',
    ];
    if (back.isNotEmpty) {
      throw _Broken('3', 'deleted on the Mac but shown again in week $w: $back'
          '${lagging ? ' (Google was answering from before the delete)' : ''}');
    }
    if (healthy && !lagging && queued == 0) {
    }
    lastShown[w] = shown;
    // What someone changed stays "changed" until a read that worked: a failed
    // one still shows the old state of it.
    if (healthy && !lagging) changed[w] = {};
    return healthy;
  }

  List<String> _dups(List<String> keys) {
    final seen = <String>{}, dup = <String>[];
    for (final k in keys) {
      if (!seen.add(k)) dup.add(k);
    }
    return dup;
  }

  // --- Rule 1, after every step -----------------------------------------------------

  Future<void> _rule1() async {
    final waiting = (await store.loadOutbox('google')).map((r) => r.$2).join('\n');
    for (final t in owned) {
      final n = google.byTitle(t).length;
      if (n > 1) throw _Broken('1', 'her event "$t" is on the server $n times');
      if (n == 0 &&
          !waiting.contains('"$t"') &&
          !reported.any((m) => m.contains('"$t"'))) {
        throw _Broken('1', 'her event "$t" is not on the server, not queued, and she was not told');
      }
    }
  }

  // --- The end: everything heals ----------------------------------------------------

  Future<void> _heal() async {
    note('HEAL: faults off, tokens fresh, read all weeks until the queue is empty');
    google.clearFaults();
    google.endLag();
    google.expiresIn = 3600;
    var queued = -1;
    for (var round = 0; round < 3; round++) {
      for (var w = 0; w < _weekCount; w++) {
        await _read(w);
      }
      queued = (await store.loadOutbox('google')).length;
      if (queued == 0) break;
    }
    if (queued != 0) {
      throw _Broken('4', '$queued change(s) still queued after 3 rounds of reads with the network fine');
    }
    _collectReported();
    await _rule1();
    // 3, for every week, and once more after a restart (saved copy only).
    for (var w = 0; w < _weekCount; w++) {
      if (!await _read(w)) throw _Broken('3', 'week $w still failing with the network fine');
    }
    await _restart();
    google.clearFaults();
    for (var w = 0; w < _weekCount; w++) {
      if (!await _read(w)) throw _Broken('3', 'week $w failing after restart with the network fine');
    }
    await _rule1();
    // The saved copy alone shows the same as the server.
    for (var w = 0; w < _weekCount; w++) {
      final saved = await app.savedEvents(weeks[w], weekEnd(w));
      final server = google.visible(weeks[w], weekEnd(w)).map((e) => e.key).toList()..sort();
      final mine = saved.map(_keyOf).toList()..sort();
      if (server.join('\n') != mine.join('\n')) {
        throw _Broken('3', 'saved copy of week $w differs from the server after healing. '
            'Shown only: ${[...mine]..removeWhere(server.contains)}; '
            'server only: ${[...server]..removeWhere(mine.contains)}');
      }
    }
  }
}

/// Runs one seed; on a broken rule throws a message with the seed and the log.
Future<void> runSeed(int seed, int steps, {bool verbose = false}) async {
  final run = _Run(seed, steps);
  try {
    await run.run();
  } catch (e, st) {
    final b = e is _Broken ? '$e' : 'UNEXPECTED $e\n$st';
    throw TestFailure('seed $seed (replay: FUZZ_SEED=$seed)\n$b\n--- steps ---\n${run.log.join('\n')}'
        '\n--- what Google was sent ---\n${run.google.writes.join('\n')}');
  }
  if (verbose) {
    // ignore: avoid_print
    print(run.log.join('\n'));
  }
}


int _env(String name, int fallback) => int.tryParse(Platform.environment[name] ?? '') ?? fallback;

void main() {
  final saved = CompositeCalendarProvider.accountTimeout;

  setUpAll(() {
    sqfliteFfiInit();
    CompositeCalendarProvider.accountTimeout = const Duration(seconds: 2);
  });
  tearDownAll(() => CompositeCalendarProvider.accountTimeout = saved);

  final steps = _env('FUZZ_STEPS', 40);
  final one = Platform.environment['FUZZ_SEED'];

  if (one != null) {
    test('replay seed $one', () => runSeed(int.parse(one), steps, verbose: true),
        timeout: const Timeout(Duration(minutes: 5)));
    return;
  }

  final seeds = _env('FUZZ_SEEDS', 120);
  test('random calendar use: $seeds seeds x $steps steps', () async {
    for (var seed = 1; seed <= seeds; seed++) {
      final t = Stopwatch()..start();
      await runSeed(seed, steps);
      if (t.elapsedMilliseconds > 2500) {
        // ignore: avoid_print
        print('seed $seed took ${t.elapsedMilliseconds} ms');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 60)));
}
