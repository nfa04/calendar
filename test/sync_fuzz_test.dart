// Randomised test of the notebook sync: several devices share one fake server,
// edit notes offline, with clocks that disagree, and sync in any order (also
// at the same moment). Afterwards they must all hold the same notes, no edit
// may have been lost, and syncing must settle.
//
// FUZZ_SEEDS=n runs more seeds, FUZZ_SEED=n replays one.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A server that keeps a version per item and refuses a write that expected
/// another version, like CalDAV's If-Match.
class _Server {
  final items = <String, (RemoteItem, int)>{};
  var _n = 0;
  int writes = 0;
}

class _Backend implements SyncBackend {
  _Backend(this.server);
  final _Server server;
  bool down = false;

  Future<void> _hop() async {
    if (down) throw const SyncException('offline', fatal: true);
    await Future<void>.delayed(Duration.zero);
    if (down) throw const SyncException('offline', fatal: true);
  }

  @override
  String get label => 'fake';
  @override
  bool get ready => true;
  @override
  bool get signedOut => false;
  @override
  String? get account => 'fake';
  @override
  Future<void> prepare() => _hop();
  @override
  Future<Map<String, String>> list() async {
    await _hop();
    return {for (final e in server.items.entries) e.key: 'v${e.value.$2}'};
  }

  @override
  Future<RemoteItem?> read(String id) async {
    await _hop();
    return server.items[id]?.$1;
  }

  @override
  Future<String?> write(RemoteItem item, {String? expected}) async {
    await _hop();
    final cur = server.items[item.id];
    if (expected == null ? cur != null : cur == null || 'v${cur.$2}' != expected) {
      throw const SyncConflict();
    }
    server.writes++;
    final v = ++server._n;
    server.items[item.id] = (item, v);
    return 'v$v';
  }
}

class _Notes extends SyncAdapter {
  final data = <String, String>{};
  @override
  String get prefix => 'note';
  @override
  Future<List<String>> keys() async => data.keys.toList();
  @override
  Future<Uint8List?> read(String key) async =>
      data[key] == null ? null : Uint8List.fromList(utf8.encode(data[key]!));
  @override
  Future<void> write(String key, Uint8List? d) async {
    if (d == null) {
      data.remove(key);
    } else {
      data[key] = utf8.decode(d);
    }
  }

  @override
  Uint8List? merge(String key, Uint8List local, Uint8List remote) =>
      Uint8List.fromList(utf8.encode(
          mergeNoteTexts(utf8.decode(local), utf8.decode(remote))));
}

class _Dev {
  _Dev(this.name, this.engine, this.notes, this.backend);
  final String name;
  final SyncEngine engine;
  final _Notes notes;
  final _Backend backend;
}

Future<void> _run(int seed, {required bool deletes}) async {
  final rnd = Random(seed);
  final server = _Server();
  var tick = 0;
  final devs = <_Dev>[];
  final nDevs = 2 + rnd.nextInt(2);
  for (var i = 0; i < nDevs; i++) {
    final skew = (rnd.nextInt(7200) - 3600) * 1000; // up to an hour either way
    final engine = SyncEngine(
      debounce: const Duration(days: 1),
      retryFirst: const Duration(days: 1),
      clock: () => 1800000000000 + skew + (++tick),
    );
    final dir = Directory.systemTemp.createTempSync('sync_fuzz');
    addTearDown(() => deleteTempDir(dir));
    final store = await PlannerStore.open(path: '${dir.path}/planner.db');
    final notes = _Notes();
    await engine.attach(store, [notes]);
    await engine.setEnabled(true);
    final backend = _Backend(server);
    engine.backend = backend;
    devs.add(_Dev('d$i', engine, notes, backend));
  }

  final keys = ['a', 'b', 'c'];
  final written = <String, Set<String>>{}; // key -> tokens typed
  final deleted = <String>{};
  var n = 0;
  final log = <String>[];

  void edit(_Dev d, String k) {
    final cur = d.notes.data[k];
    if (deletes && cur != null && rnd.nextInt(6) == 0) {
      d.notes.data.remove(k);
      deleted.add(k);
      log.add('${d.name} deletes $k');
    } else {
      final token = '<${d.name}.${n++}>';
      d.notes.data[k] = cur == null ? token : '$cur $token';
      written.putIfAbsent(k, () => {}).add(token);
      log.add('${d.name} types $token into $k');
    }
    d.engine.touch('note/$k');
  }

  final steps = 20 + rnd.nextInt(40);
  for (var s = 0; s < steps; s++) {
    final d = devs[rnd.nextInt(devs.length)];
    switch (rnd.nextInt(10)) {
      case 0 || 1 || 2 || 3:
        edit(d, keys[rnd.nextInt(keys.length)]);
      case 4:
        d.backend.down = !d.backend.down;
        log.add('${d.name} ${d.backend.down ? 'goes offline' : 'comes online'}');
      case 5 || 6:
        log.add('${d.name} syncs');
        await d.engine.syncNow();
      default:
        // Two devices sync at the very same moment.
        final e = devs[rnd.nextInt(devs.length)];
        log.add('${d.name} and ${e.name} sync together');
        await Future.wait([d.engine.syncNow(), if (e != d) e.engine.syncNow()]);
    }
  }

  // Everyone comes back and syncs until nothing moves.
  for (final d in devs) {
    d.backend.down = false;
  }
  String snapshot() => '${server.writes}|${[
        for (final d in devs) d.notes.data.toString()
      ].join('|')}';
  var settled = false;
  for (var round = 0; round < 8 && !settled; round++) {
    final before = snapshot();
    for (final d in devs) {
      await d.engine.syncNow();
    }
    settled = snapshot() == before;
  }
  final why = 'seed $seed\n${log.join('\n')}';
  expect(settled, isTrue, reason: 'sync did not settle\n$why');
  for (final d in devs) {
    expect(d.engine.error, isNull, reason: '${d.name}: ${d.engine.error}\n$why');
    // The very last round did nothing: no stalled dirty items.
  }
  for (final k in keys) {
    final texts = {for (final d in devs) d.notes.data[k]};
    expect(texts, hasLength(1), reason: 'devices differ on $k: $texts\n$why');
    if (deletes && deleted.contains(k)) continue;
    final text = texts.single ?? '';
    for (final t in written[k] ?? <String>{}) {
      expect(text.contains(t), isTrue,
          reason: 'edit $t of $k was lost: "$text"\n$why');
    }
  }
  for (final d in devs) {
    d.engine.dispose();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProblemCenter.instance.reset();
  });

  final one = int.tryParse(Platform.environment['FUZZ_SEED'] ?? '');
  final count = int.tryParse(Platform.environment['FUZZ_SEEDS'] ?? '') ?? 30;
  final seeds = one != null ? [one] : List.generate(count, (i) => i + 1);

  // Fixed regressions: a delete and an edit stamped with the same time by two
  // skewed clocks must not be taken for the same edit.
  test('regression: seed 378 with deletes converges', () => _run(100378, deletes: true));

  for (final seed in seeds) {
    test('notes sync, seed $seed: converges, loses no edit',
        () => _run(seed, deletes: false),
        timeout: const Timeout(Duration(seconds: 60)));
    test('notes sync with deletes, seed $seed: converges',
        () => _run(seed + 100000, deletes: true),
        timeout: const Timeout(Duration(seconds: 60)));
  }
}
