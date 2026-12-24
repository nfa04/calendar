// The notebook moves to another account, which may hold a notebook of its own:
// what contradicts is asked about, never decided by who edited last.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/notebook_choice.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_dir.dart';

/// One account's server; CalDAV-like version checks.
class _Account {
  _Account(this.name);
  final String name;
  final items = <String, (RemoteItem, int)>{};
  var n = 0;

  void put(String id, String? text, int at) => items[id] = (
        RemoteItem(
            id: id,
            updatedAt: at,
            deleted: text == null,
            data: Uint8List.fromList(utf8.encode(text ?? ''))),
        ++n
      );
  String? text(String id) {
    final i = items[id]?.$1;
    return i == null || i.deleted ? null : utf8.decode(i.data);
  }
}

class _Backend extends SyncBackend {
  _Backend(this.on);
  _Account on;

  /// Runs before each write.
  void Function(String id)? beforeWrite;
  @override
  String get label => on.name;
  @override
  String? get account => on.name;
  @override
  bool get ready => true;
  @override
  Future<void> prepare() async {}
  @override
  Future<Map<String, String>> list() async =>
      {for (final e in on.items.entries) e.key: 'v${e.value.$2}'};
  @override
  Future<RemoteItem?> read(String id) async => on.items[id]?.$1;
  @override
  Future<String?> write(RemoteItem item, {String? expected}) async {
    beforeWrite?.call(item.id);
    final cur = on.items[item.id];
    if (expected != (cur == null ? null : 'v${cur.$2}')) throw const SyncConflict();
    on.items[item.id] = (item, ++on.n);
    return 'v${on.n}';
  }
}

class _Kind extends SyncAdapter {
  _Kind(this.prefix, {this.joins = false});
  @override
  final String prefix;
  final bool joins;
  final data = <String, String>{};
  @override
  Future<List<String>> keys() async => data.keys.toList();
  @override
  Future<Uint8List?> read(String key) async =>
      data[key] == null ? null : Uint8List.fromList(utf8.encode(data[key]!));
  @override
  Future<void> write(String key, Uint8List? d) async =>
      d == null ? data.remove(key) : data[key] = utf8.decode(d);
  @override
  Uint8List? merge(String key, Uint8List local, Uint8List remote) => joins
      ? Uint8List.fromList(utf8.encode('${utf8.decode(local)}+${utf8.decode(remote)}'))
      : null;
}

void main() {
  late PlannerStore store;
  late SyncEngine engine;
  late _Backend backend;
  late _Kind colors, notes;
  late _Account a, b;
  var asked = 0;

  Future<SyncEngine> start() async {
    final e = SyncEngine(
        debounce: const Duration(days: 1), retryFirst: const Duration(days: 1));
    addTearDown(e.dispose);
    await e.attach(store, [colors, notes]);
    e.backend = backend;
    e.ask = () async => asked++;
    return e;
  }

  void edit(_Kind kind, String key, String? v) {
    v == null ? kind.data.remove(key) : kind.data[key] = v;
    engine.touch('${kind.prefix}/$key');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({'sync_enabled': true});
    ProblemCenter.instance.reset();
    asked = 0;
    final dir = Directory.systemTemp.createTempSync('notebook_switch');
    addTearDown(() => deleteTempDir(dir));
    store = await PlannerStore.open(path: '${dir.path}/planner.db');
    colors = _Kind('color');
    notes = _Kind('note', joins: true);
    a = _Account('a');
    b = _Account('b');
    backend = _Backend(a);
    engine = await start();
    // In account a: a changed and a deleted colour.
    edit(colors, 'changed', 'mine');
    edit(colors, 'deleted', 'x');
    edit(notes, 'n', 'here');
    await engine.syncNow();
    edit(colors, 'deleted', null);
    await engine.syncNow();
    expect(engine.error, isNull);
    // Account b edited all of it later, by its clock.
    final later = DateTime.now().millisecondsSinceEpoch + 1000000;
    b.put('color/changed', 'theirs', later);
    b.put('color/deleted', 'back', later);
    b.put('color/only b', 'b', later);
    b.put('note/n', 'there', later);
  });

  test('nothing is changed on either side before the choice', () async {
    backend.on = b;
    await engine.syncNow();
    expect(engine.choiceNeeded, isTrue);
    expect(asked, 1);
    await engine.syncNow(); // and it is not asked again and again
    expect(asked, 1);
    expect(colors.data, {'changed': 'mine'});
    expect(notes.data, {'n': 'here'});
    expect(b.n, 4);
    final p = ProblemCenter.instance.active.single;
    expect(p.actionLabel, 'Choose…');
    await p.action!();
    expect(asked, 2);
    // Another start asks again.
    engine = await start();
    await engine.syncNow();
    expect(engine.choiceNeeded, isTrue);
  });

  test("keeping this device's", () async {
    backend.on = b;
    await engine.syncNow();
    await engine.choose(NotebookCopy.device);
    expect(engine.error, isNull);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(colors.data, {'changed': 'mine', 'only b': 'b'});
    expect(b.text('color/changed'), 'mine');
    expect(b.text('color/deleted'), isNull);
    expect(notes.data['n'], 'here+there');
    expect(b.text('note/n'), 'here+there');
  });

  test("keeping the account's", () async {
    edit(colors, 'only here', 'h');
    b.put('color/gone in b', null, 1);
    edit(colors, 'gone in b', 'z');
    backend.on = b;
    await engine.syncNow();
    await engine.choose(NotebookCopy.account);
    expect(engine.error, isNull);
    expect(colors.data,
        {'changed': 'theirs', 'deleted': 'back', 'only b': 'b', 'only here': 'h'});
    expect(b.text('color/only here'), 'h');
    expect(notes.data['n'], 'here+there');
    // The choice was for the move only: later edits count as usual.
    edit(colors, 'changed', 'newer');
    await engine.syncNow();
    expect(b.text('color/changed'), 'newer');
  });

  test('a choice holds until everything is settled, over a restart', () async {
    backend.on = b;
    await engine.syncNow();
    backend.beforeWrite = (_) => throw const SyncException('offline', fatal: true);
    await engine.choose(NotebookCopy.device);
    expect(engine.error, 'offline');
    b.put('color/changed', 'theirs 2', DateTime.now().millisecondsSinceEpoch + 9000000);
    backend.beforeWrite = null;
    engine = await start();
    await engine.syncNow();
    expect(engine.choiceNeeded, isFalse);
    expect(colors.data['deleted'], isNull);
    expect(b.text('color/deleted'), isNull);
  });

  test('an account that contradicts nothing is not asked about', () async {
    for (final id in ['color/changed', 'color/deleted']) {
      b.items.remove(id);
    }
    b.put('color/changed', 'mine', 5);
    backend.on = b;
    await engine.syncNow();
    expect(engine.error, isNull);
    expect(asked, 0);
    expect(colors.data, {'changed': 'mine', 'only b': 'b'});
    expect(notes.data['n'], 'here+there');
    expect(b.items['color/deleted']!.$1.deleted, isTrue);
  });

  test('going back to the old account before choosing changes nothing', () async {
    final before = a.n;
    backend.on = b;
    await engine.syncNow();
    backend.on = a;
    await engine.syncNow();
    expect(engine.choiceNeeded, isFalse);
    expect(engine.error, isNull);
    expect(ProblemCenter.instance.active, isEmpty);
    expect(a.n, before);
    expect(colors.data, {'changed': 'mine'});
  });

  test('an account changed in the middle of a sync gets nothing unasked', () async {
    edit(colors, 'one', '1');
    edit(colors, 'two', '2');
    var writes = 0;
    backend.beforeWrite = (_) {
      if (++writes == 1) backend.on = b;
    };
    await engine.syncNow();
    // Only the write already under way.
    expect(writes, 1);
    expect(b.text('color/changed'), 'theirs');
    backend.beforeWrite = null;
    await engine.syncNow();
    expect(engine.choiceNeeded, isTrue);
  });

  testWidgets('the question: Later waits, a choice is carried out', (t) async {
    late BuildContext context;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    await t.runAsync(() async {
      backend.on = b;
      await engine.syncNow();
    });
    var done = askWhichNotebook(context, engine);
    askWhichNotebook(context, engine); // never two on top of each other
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.text('Later'));
    await t.pumpAndSettle();
    await done;
    expect(engine.choiceNeeded, isTrue);

    done = askWhichNotebook(context, engine);
    await t.pumpAndSettle();
    await t.tap(find.text("Keep the account's"));
    await t.pump();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pumpAndSettle();
    expect(engine.choiceNeeded, isFalse);
    expect(colors.data['changed'], 'theirs');
  });
}
