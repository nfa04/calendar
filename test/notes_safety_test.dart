// Notes, handwriting and the sync bookkeeping never lose what was typed
// because a save failed or a remote copy arrived at the wrong moment; the
// notebook stays in a signed-out account; unreadable rows are reported.
import 'dart:io';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/save_guard.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:pen_ink/pen_ink.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PlannerStore> _store() async {
  final dir = Directory.systemTemp.createTempSync('notes_safety');
  addTearDown(() => deleteTempDir(dir));
  return PlannerStore.open(path: '${dir.path}/planner.db');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProblemCenter.instance.reset();
  });

  test('a failed save keeps the text, shows a problem, and clears when it works', () async {
    final guard = SaveGuard()..retryEvery = const Duration(days: 1);
    var broken = true;
    final saved = <String>[];
    var text = 'one';
    Future<void> save() async {
      if (broken) throw Exception('disk full');
      saved.add(text);
    }

    await guard.run('note/k', save);
    expect(ProblemCenter.instance.active.single.source, 'notes');
    expect(ProblemCenter.instance.active.single.actionLabel, isNotNull);
    text = 'one two'; // typed meanwhile
    broken = false;
    await ProblemCenter.instance.active.single.action!();
    expect(saved, ['one two']); // the newest text, not the one that failed
    expect(ProblemCenter.instance.active, isEmpty);
  });

  test('Notes: a note whose save fails stays in memory and is reported', () async {
    final store = await _store();
    final notes = Notes(store, {});
    SaveGuard.instance.retryEvery = const Duration(days: 1);
    await store.close();
    notes['k'] = 'typed';
    await notes.flush();
    expect(notes['k'], 'typed');
    expect(ProblemCenter.instance.active.map((p) => p.id), contains(SaveGuard.problemId));
    SaveGuard.instance.retryEvery = const Duration(seconds: 10);
    await SaveGuard.instance.retry(); // still failing: stays
    expect(notes['k'], 'typed');
  });

  test('a remote note arriving while she types does not drop the keystrokes', () async {
    final store = await _store();
    final notes = Notes(store, {'k': 'start'});
    notes['k'] = 'start and my new words'; // still in the debounce timer
    await notes.applyRemote('k', 'start and their words');
    expect(notes['k'], contains('my new words'));
    expect(notes['k'], contains('their words'));
    expect((await store.loadNotes())['k'], notes['k']);
  });

  test('remote handwriting arriving mid-stroke keeps the new strokes', () async {
    final store = await _store();
    final book = InkBook.instance;
    await book.attach(store);
    final mine = InkStroke(points: [const Offset(1, 1), const Offset(5, 5)]);
    final theirs = InkStroke(points: [const Offset(9, 9), const Offset(2, 8)]);
    book.add('day', mine); // saved by a timer in 600 ms: pending
    await book.applyRemote('day', InkCodec.encode([theirs]));
    expect(book.strokesOf('day'), hasLength(2));
    final stored = (await store.loadInk())['day']!;
    expect(InkCodec.decode(stored), hasLength(2));
    await book.flush();
  });

  test('the notebook stays with a signed-out account', () async {
    SharedPreferences.setMockInitialValues({
      'caldav_url': 'https://a.org/dav/',
      'caldav_user': 'ann',
      'caldav_pass': 'x',
      'caldav_refused': true,
      'google_refresh': 'rt',
      'google_email': 'me@x.com',
    });
    final accounts = CalendarAccounts(
      firstDav: CalDavProvider(),
      firstGoogle: GoogleCalendarProvider(),
    );
    await accounts.load();
    expect(accounts.slots.first.needsSignIn, isTrue);
    expect(accounts.notebook, same(accounts.slots.first));
  });

  test('unreadable photo and page rows are reported and kept', () async {
    final store = await _store();
    await store.savePhotoMeta('p1', 'not json');
    await store.savePhotoMeta('p2', 'also not');
    await PhotoBook.instance.attach(store);
    expect(ProblemCenter.instance.active.single.message, contains('2 photos'));
    expect((await store.loadPhotoMeta()).keys, containsAll(['p1', 'p2']));
    await store.savePage('x', '{{');
    await NotesBook.instance.attach(store);
    expect(ProblemCenter.instance.active.map((p) => p.id), contains('pages-unreadable'));
    expect((await store.loadPages()).keys, contains('x'));
  });

  test('a sync error is a lasting problem, cleared when sync works', () async {
    final store = await _store();
    final engine = SyncEngine(retryFirst: const Duration(days: 1), debounce: const Duration(days: 1));
    await engine.attach(store, []);
    await engine.setEnabled(true);
    engine.backend = _Failing();
    await engine.syncNow();
    expect(ProblemCenter.instance.active.single.source, 'sync');
    (engine.backend as _Failing).fail = false;
    await engine.syncNow();
    expect(ProblemCenter.instance.active, isEmpty);
    engine.dispose();
  });
}

class _Failing extends SyncBackend {
  bool fail = true;
  @override
  String get label => 'x';
  @override
  bool get ready => true;
  @override
  Future<void> prepare() async {
    if (fail) throw const SyncException('server down', fatal: true);
  }

  @override
  Future<Map<String, String>> list() async => {};
  @override
  Future<RemoteItem?> read(String id) async => null;
  @override
  Future<String?> write(RemoteItem item, {String? expected}) async => null;
}
