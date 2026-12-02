// A friend's Mac runs 1.0.3 and has her saved data. This installs the current
// code over it: test/fixtures/v1_0_3/ holds the planner.db, the
// SharedPreferences and the notebook server's copy exactly as the 1.0.3 code
// (commit c9b8466) left them, made by running 1.0.3's own OfflineCalendar,
// Notes, InkBook and SyncEngine against fakes while Google was unreachable
// (see "How the fixture was made" at the bottom). Dates are fixed: this week
// is Monday 30 Nov 2026, next week 7 Dec.
//
// The fixture holds: Google events for two weeks (timed, all-day, repeating),
// one event created offline ("Dentist (made offline)", Tue 8 Dec 10:00), one
// edit ("Team lunch" -> "Team lunch moved", 12:30) and one delete ("Old
// meeting"), four notes, three day colours, two ink strokes, and the sync
// meta after a sync (note 2026-12-01 edited since and not yet uploaded; note
// 2026-12-04 changed on the phone since).
//
// Run it twice: normally and with TZ=Europe/Zurich (timed offline events are
// stored in UTC now).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/composite_calendar_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/adapters.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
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

/// The notebook server as 1.0.3 left it, with CalDAV-like version checks.
class _Backend implements SyncBackend {
  _Backend(Map<String, dynamic> json) {
    json.forEach((id, v) {
      final m = v as Map<String, dynamic>;
      items[id] = RemoteItem(
          id: id,
          updatedAt: m['updatedAt'] as int,
          deleted: m['deleted'] as bool,
          data: base64.decode(m['data'] as String));
      versions[id] = m['version'] as String;
    });
    _n = 100;
  }
  final items = <String, RemoteItem>{};
  final versions = <String, String>{};
  final writes = <String>[];
  var conflicts = 0, _n = 0;
  @override
  String get label => 'Google Calendar';
  @override
  bool get ready => true;
  @override
  bool get signedOut => false;
  @override
  Future<void> prepare() async {}
  @override
  Future<Map<String, String>> list() async => {...versions};
  @override
  Future<RemoteItem?> read(String id) async => items[id];
  @override
  Future<String?> write(RemoteItem item, {String? expected}) async {
    final cur = versions[item.id];
    if (expected == null ? cur != null : cur != expected) {
      conflicts++;
      throw const SyncConflict();
    }
    writes.add(item.id);
    items[item.id] = item;
    return versions[item.id] = 'v${++_n}';
  }

  String text(String id) => utf8.decode(items[id]!.data);
}

const _fixtures = 'test/fixtures/v1_0_3';

void main() {
  setUpAll(sqfliteFfiInit);

  late Directory dir;
  late String dbPath;
  late PlannerStore store;
  late FakeGoogle google;
  late CalendarAccounts accounts;
  late CompositeCalendarProvider app;
  late Map<String, dynamic> prefsJson;

  final w0 = DateTime(2026, 11, 30), w1 = DateTime(2026, 12, 7), w2 = DateTime(2026, 12, 14);
  DateTime at(DateTime m, int d, int h, [int mi = 0]) => DateTime(m.year, m.month, m.day + d, h, mi);

  /// The server as it was when 1.0.3 saved the events (same calls, same ids).
  FakeGoogle makeGoogle() {
    final g = FakeGoogle();
    g.add('Standup', at(w0, 1, 9), at(w0, 1, 9, 15), rrule: 'FREQ=DAILY;COUNT=10');
    g.add('Team lunch', at(w0, 2, 12), at(w0, 2, 13));
    g.add('Old meeting', at(w0, 3, 15), at(w0, 3, 16));
    g.add('Doctor', at(w0, 4, 8, 30), at(w0, 4, 9, 30), calendar: 'work@x.com');
    g.add('Masha birthday party', at(w0, 2, 0), at(w0, 3, 0), allDay: true);
    g.add('Book review', at(w1, 1, 18), at(w1, 1, 19, 30));
    g.add('Yoga', at(w1, 2, 7), at(w1, 2, 8), rrule: 'FREQ=WEEKLY;COUNT=4');
    g.add('Conference', at(w1, 3, 0), at(w1, 5, 0), allDay: true);
    g.add('Piano', at(w1, 4, 16), at(w1, 4, 17));
    return g;
  }

  Future<void> launch() async {
    accounts = CalendarAccounts(
      firstDav: CalDavProvider(client: MockClient((r) async => http.Response('', 500))),
      firstGoogle: GoogleCalendarProvider(
          clientId: 'id',
          clientSecret: 's',
          client: google.client,
          requestTimeout: const Duration(seconds: 5)),
    );
    await accounts.load();
    app = CompositeCalendarProvider(device: _NoDevice(), accounts: accounts);
  }

  void stop() {
    for (final a in accounts.slots) {
      a.provider.dispose();
    }
  }

  Future<void> openApp() async {
    SharedPreferences.setMockInitialValues({...prefsJson});
    store = await PlannerStore.open(path: dbPath);
    CalendarOutbox.instance.attach(store);
    CalendarOutbox.instance.queued.value = 0;
    CalendarOutbox.instance.takeFailures();
    OfflineCalendar.isHidden = (_) => false;
    ProblemCenter.instance.reset();
    google = makeGoogle();
    await launch();
  }

  Future<List<String>> titles(DateTime from, DateTime to) async =>
      [for (final e in (await app.readEvents(from, to)).events) e.title]..sort();

  String hm(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('upgrade103');
    dbPath = '${dir.path}/planner.db';
    File('$_fixtures/planner.db').copySync(dbPath);
    prefsJson = jsonDecode(File('$_fixtures/prefs.json').readAsStringSync()) as Map<String, dynamic>;
    await openApp();
  });

  tearDown(() async {
    stop();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await store.close();
    dir.deleteSync(recursive: true);
  });

  final everyone = [
    'Book review', 'Conference', 'Dentist (made offline)', 'Doctor', 'Masha birthday party',
    'Piano', for (var i = 0; i < 10; i++) 'Standup', // 1-10 Dec
    'Team lunch moved', 'Yoga', // 9 Dec (the next ones are after w2)
  ];

  test('the database upgrades to schema 6 and keeps every row', () async {
    await store.close();
    final db = await databaseFactoryFfi.openDatabase(dbPath, options: OpenDatabaseOptions(readOnly: true));
    final tables = [
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'"))
        r['name'] as String
    ];
    expect(tables, containsAll(['sent', 'failed', 'event_cache', 'outbox', 'notes', 'ink', 'day_colors', 'sync_meta']));
    Future<int> n(String t) async => (await db.rawQuery('SELECT count(*) AS c FROM $t')).single['c'] as int;
    expect(await n('outbox'), 3);
    expect(await n('notes'), 4);
    expect(await n('day_colors'), 3);
    expect(await n('ink'), 1);
    expect(await n('sync_meta'), 8);
    expect(await n('event_cache'), greaterThan(12));
    expect((await db.rawQuery('PRAGMA user_version')).single['user_version'], 6);
    await db.close();
    store = await PlannerStore.open(path: dbPath); // for tearDown
  });

  test('with no network, her saved events and the waiting changes all show', () async {
    google.inject(Fault.offline, on: Target.all);
    final a = await app.readEvents(w0, w2);
    expect(a.events.map((e) => e.title).toList()..sort(), everyone);
    final byTitle = {for (final e in a.events) e.title: e};
    // The waiting edit moved the lunch; the waiting create is on its day.
    expect(hm(byTitle['Team lunch moved']!.start), '12:30');
    expect(byTitle['Dentist (made offline)']!.start, at(w1, 1, 10));
    expect(byTitle['Dentist (made offline)']!.end, at(w1, 1, 11));
    expect(byTitle['Masha birthday party']!.isAllDay, isTrue);
    expect(byTitle['Masha birthday party']!.start, at(w0, 2, 0));
    expect(byTitle['Conference']!.isAllDay, isTrue);
    expect((a.events.where((e) => e.title == 'Old meeting')), isEmpty, reason: 'the waiting delete');
    // Week by week, as the screen asks.
    expect((await titles(w0, w1)).where((t) => t == 'Standup').length, 6); // Tue 1 Dec .. Sun 6 Dec
    expect(await titles(w1, w2), contains('Dentist (made offline)'));
    // Nothing is called an error: being offline is a quiet note at most.
    final bad = ProblemCenter.instance.active.where((p) => p.level != ProblemLevel.offline);
    expect(bad, isEmpty, reason: '${ProblemCenter.instance.active.map((p) => p.message)}');
    expect(CalendarOutbox.instance.takeFailures(), isEmpty);
    // Still the same account: nothing saved was thrown away.
    final p = await SharedPreferences.getInstance();
    expect(p.getString('calendar_cache_account_google'), 'masha@example.com');
    expect(CalendarOutbox.instance.queued.value, 3);
    expect(google.writes, isEmpty);
  });

  test('saved events show before the network answers (savedEvents)', () async {
    final off = accounts.slots.last.provider as OfflineCalendar;
    final s = await off.savedEvents(w0, w2);
    expect(s.map((e) => e.title), containsAll(['Team lunch moved', 'Dentist (made offline)', 'Piano']));
    expect(s.map((e) => e.title), isNot(contains('Old meeting')));
  });

  for (final restart in [false, true]) {
    test('when Google answers the waiting create, edit and delete are sent once${restart ? ' (after another restart)' : ''}', () async {
      google.inject(Fault.offline, on: Target.all);
      await titles(w0, w2); // opened offline first, as on a Mac coming out of sleep
      google.clearFaults();
      if (restart) {
        stop();
        CalendarOutbox.instance.queued.value = 0;
        await launch();
      }
      final first = await titles(w0, w2);
      expect(first, everyone);
      expect(google.writes.where((w) => w.startsWith('POST')), hasLength(1), reason: '${google.writes}');
      expect(google.writes.where((w) => w.startsWith('PATCH')), hasLength(1), reason: '${google.writes}');
      expect(google.writes.where((w) => w.startsWith('DELETE')), hasLength(1), reason: '${google.writes}');
      expect(google.byTitle('Dentist (made offline)'), hasLength(1));
      final d = google.byTitle('Dentist (made offline)').single;
      expect(d.start, at(w1, 1, 10));
      expect(d.end, at(w1, 1, 11));
      expect(google.byTitle('Team lunch'), isEmpty);
      final l = google.byTitle('Team lunch moved').single;
      expect(l.start, at(w0, 2, 12, 30));
      expect(l.end, at(w0, 2, 13, 30));
      expect(google.byTitle('Old meeting'), isEmpty);
      expect(google.byTitle('Standup'), hasLength(10), reason: 'the series is untouched');
      expect(await store.loadOutbox('google'), isEmpty);
      expect(CalendarOutbox.instance.queued.value, 0);
      expect(CalendarOutbox.instance.takeFailures(), isEmpty);
      expect(ProblemCenter.instance.active, isEmpty,
          reason: '${ProblemCenter.instance.active.map((p) => '${p.id}: ${p.message}')}');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('calendar_cache_account_google'), 'masha@example.com');
      // Reading again, and after a restart, sends nothing and shows no copies.
      final before = google.writes.length;
      expect(await titles(w0, w2), everyone);
      stop();
      await launch();
      expect(await titles(w0, w2), everyone);
      expect(google.writes.length, before, reason: '${google.writes}');
      expect(google.byTitle('Dentist (made offline)'), hasLength(1));
    });
  }

  test('notes, ink and day colours are intact', () async {
    final notes = await store.loadNotes();
    expect(notes, {
      '2026-11-30': 'Plan the week.\nBuy flowers for Anna.',
      '2026-12-01': 'Call grandma.\nAsk about Sunday.',
      '2026-12-02': 'Wednesday: piano lesson at 4. Practise the Chopin.',
      '2026-12-04': "Friday dinner at Lena's\nbring wine",
    });
    expect(await store.loadDayColors(),
        {'2026-11-30': 0xFFE8A0A0, '2026-12-02': 0xFFA0C8E8, '2026-12-05': 0xFFB5E0A0});
    await InkBook.instance.attach(store);
    final strokes = InkBook.instance.strokesOf('2026-12-02');
    expect(strokes, hasLength(2));
    expect(strokes.first.points, hasLength(40));
    expect(strokes.last.width, 12);
    expect(InkBook.instance.keys, contains('2026-12-02'));
  });

  group('the first notebook sync after the upgrade', () {
    late SyncEngine engine;
    late _Backend backend;
    late Notes notes;
    late Map<String, int> colors;

    setUp(() async {
      engine = SyncEngine(
          debounce: const Duration(days: 1), retryFirst: const Duration(days: 1));
      backend = _Backend(
          jsonDecode(File('$_fixtures/server.json').readAsStringSync()) as Map<String, dynamic>);
      notes = Notes(store, await store.loadNotes());
      colors = await store.loadDayColors();
      await InkBook.instance.attach(store);
      await engine.attach(store, [
        InkSyncAdapter(),
        NoteSyncAdapter(notes),
        ColorSyncAdapter(store, colors),
      ]);
      engine.backend = backend;
    });
    tearDown(() => engine.dispose());

    test('still enabled, uploads the waiting note and pulls the phone one, with no copies or conflicts', () async {
      expect(engine.enabled, isTrue, reason: 'sync_enabled survived');
      expect(engine.lastSync, isNotNull);
      await engine.syncNow();
      expect(engine.error, isNull);
      expect(backend.conflicts, 0);
      // Her waiting edit went up, exactly once, as typed.
      expect(backend.writes, ['note/2026-12-01']);
      expect(backend.text('note/2026-12-01'), 'Call grandma.\nAsk about Sunday.');
      // The phone's edit came down.
      expect(notes['2026-12-04'], "Friday dinner at Lena's\nbring wine\nand dessert (phone)");
      expect((await store.loadNotes())['2026-12-04'], notes['2026-12-04']);
      // Nothing else changed and nothing appeared.
      expect(notes.keys.toSet(), {'2026-11-30', '2026-12-01', '2026-12-02', '2026-12-04'});
      expect(notes['2026-11-30'], 'Plan the week.\nBuy flowers for Anna.');
      expect(notes['2026-12-02'], 'Wednesday: piano lesson at 4. Practise the Chopin.');
      expect(colors, {'2026-11-30': 0xFFE8A0A0, '2026-12-02': 0xFFA0C8E8, '2026-12-05': 0xFFB5E0A0});
      expect(InkBook.instance.strokesOf('2026-12-02'), hasLength(2));
      expect(backend.items.keys.toSet(), hasLength(8));
      expect(ProblemCenter.instance.active, isEmpty,
          reason: '${ProblemCenter.instance.active.map((p) => p.message)}');
      // It settles: a second sync does nothing.
      backend.writes.clear();
      await engine.syncNow();
      expect(backend.writes, isEmpty);
      expect(engine.error, isNull);
      expect(notes.keys.toSet(), hasLength(4));
    });

    test('a note changed on both sides keeps both edits', () async {
      // Typed here since the sync, and edited on the phone meanwhile.
      notes['2026-12-02'] = 'Wednesday: piano lesson at 4. Practise the Chopin.\nAlso: tuner at 5.';
      await notes.flush();
      engine.touch('note/2026-12-02'); // what Notes does with the shared engine
      backend.items['note/2026-12-02'] = RemoteItem(
          id: 'note/2026-12-02',
          updatedAt: DateTime.now().millisecondsSinceEpoch + 9000,
          data: Uint8List.fromList(utf8.encode('Wednesday: piano lesson at 4. Practise the Chopin.\nphone: bring music')));
      backend.versions['note/2026-12-02'] = 'v55';
      await engine.syncNow();
      expect(engine.error, isNull);
      final t = notes['2026-12-02']!;
      expect(t, contains('Also: tuner at 5.'));
      expect(t, contains('phone: bring music'));
      expect(t, contains('Practise the Chopin.'));
      expect(notes.keys.toSet(), hasLength(4), reason: 'no conflict copies');
      expect(backend.text('note/2026-12-02'), t);
    });
  });

  test('the Google sign-in is kept: no signed-out state, token still works', () async {
    final g = accounts.slots.last.provider.inner as GoogleCalendarProvider;
    expect(g.signedIn, isTrue);
    expect(g.needsSignIn, isFalse);
    expect(accounts.slots.where((a) => a.needsSignIn), isEmpty);
    expect(accounts.set.map((a) => a.key), ['google']);
    final p = await SharedPreferences.getInstance();
    expect(p.getString('google_refresh'), 'rt');
    expect(p.getString('google_email'), 'masha@example.com');
    await titles(w0, w2); // a real request through the token
    expect(g.needsSignIn, isFalse);
    expect(await p.getString('google_refresh'), 'rt');
    expect(p.getString('theme_style'), 'classic');
    expect(p.getInt('ink_color'), 2);
    expect(p.getBool('sync_enabled'), isTrue);
  });
}
