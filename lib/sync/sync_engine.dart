import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../problems.dart';
import '../storage/planner_store.dart';
import 'save_guard.dart';
import 'sync_backend.dart';

/// How one kind of notebook data is stored on this device. Items are named
/// `prefix/key` for the server, e.g. `ink/2026-11-21`.
abstract class SyncAdapter {
  String get prefix;

  /// Every key held locally.
  Future<List<String>> keys();

  /// The item's bytes, or null if it does not exist (any more).
  Future<Uint8List?> read(String key);

  /// Applies a change that came from the server; null removes the item. Must
  /// not report the change back to [SyncEngine.touch].
  Future<void> write(String key, Uint8List? data);

  /// Saves edits still waiting in a debounce timer and reports them with
  /// [SyncEngine.touch], so a sync compares them instead of overwriting them.
  Future<void> flush() async {}

  /// Joins two different versions of an item that were both edited since they
  /// last agreed, keeping both edits visible. Null: this kind of item can't be
  /// joined, and the newer edit wins whole.
  Uint8List? merge(String key, Uint8List local, Uint8List remote) => null;
}

/// Keeps the notebook identical on every device that shares a backend.
///
/// Each item carries a version tag from the server. An item edited here and
/// changed on the server since the last sync is a conflict, found by the tags
/// and not by comparing clocks: the adapter joins the two copies so neither
/// edit is lost, and when it can't the newer edit wins. A copy nobody edited
/// here simply takes the server's. Deleting leaves a tombstone so it
/// propagates too (an edit beats a delete).
/// Local edits call [touch]; a sync runs shortly afterwards, when the app
/// opens, and on demand.
class SyncEngine extends ChangeNotifier {
  SyncEngine({
    this.debounce = const Duration(seconds: 6),
    this.retryFirst = const Duration(seconds: 30),
    this.retryMax = const Duration(minutes: 15),
    int Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int Function() _clock;

  static final SyncEngine instance = SyncEngine();

  final Duration debounce;

  /// After a failed sync (offline, say) it is tried again after [retryFirst],
  /// then twice as long each time up to [retryMax], until it works.
  final Duration retryFirst, retryMax;
  Duration? _retryIn;
  PlannerStore? _store;
  final _adapters = <String, SyncAdapter>{};
  final _meta = <String, SyncMeta>{};
  SyncBackend? backend;

  bool _enabled = false, _running = false, _again = false;
  Timer? _timer;
  DateTime? _lastSync;
  String? _error;

  /// Bumped whenever a sync changed local data, so screens can redraw.
  final applied = ValueNotifier<int>(0);

  bool get enabled => _enabled;
  bool get running => _running;
  DateTime? get lastSync => _lastSync;
  String? get error => _error;

  static const _kEnabled = 'sync_enabled', _kLast = 'sync_last';

  Future<void> attach(PlannerStore store, Iterable<SyncAdapter> adapters) async {
    _store = store;
    for (final a in adapters) {
      _adapters[a.prefix] = a;
    }
    _meta
      ..clear()
      ..addAll(await store.loadSyncMeta());
    final p = await SharedPreferences.getInstance();
    _enabled = p.getBool(_kEnabled) ?? false;
    final last = p.getInt(_kLast);
    _lastSync = last == null ? null : DateTime.fromMillisecondsSinceEpoch(last);
  }

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kEnabled, v);
    _error = null;
    ProblemCenter.instance.clear(_problemId);
    notifyListeners();
    if (v) syncNow();
  }

  /// Records a local edit of [id] (`prefix/key`), for the next sync.
  void touch(String id) {
    final store = _store;
    if (store == null) return;
    final old = _meta[id];
    final now = _clock();
    final m = SyncMeta(
      updatedAt: old == null || now > old.updatedAt ? now : old.updatedAt + 1,
      dirty: true,
      remoteVersion: old?.remoteVersion,
    );
    _setMeta(id, m);
    schedule();
  }

  /// Syncs soon, folding together edits made in quick succession.
  void schedule() {
    if (!_enabled || backend == null) return;
    _timer?.cancel();
    _timer = Timer(debounce, syncNow);
  }

  /// Runs a sync now. Never throws; problems end up in [error].
  Future<void> syncNow() async {
    final b = backend, store = _store;
    if (!_enabled || b == null || store == null) return;
    if (!b.ready) {
      if (b.signedOut) {
        // The sign-in notice already says so; just wait for it.
        _error = tr('Waiting for you to sign in again.');
        notifyListeners();
      } else {
        _fail(tr('No account to sync with.'));
      }
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _error = null;
    notifyListeners();
    var ok = false;
    try {
      // Typing still in a debounce timer must count as an edit, or the
      // server's copy would overwrite it.
      for (final a in _adapters.values) {
        await a.flush();
      }
      _timer?.cancel();
      await b.prepare();
      // A write refused because another device got in first is retried after
      // reading its copy; a few rounds are plenty.
      var failed = <String>[];
      for (var round = 0; round < 4; round++) {
        _conflicted = false;
        final remote = await b.list();
        await _track();
        failed = await _pull(b, remote);
        failed.addAll(await _push(b, remote));
        if (!_conflicted) break;
      }
      if (_conflicted) {
        failed.add(tr('another device kept changing it'));
      }
      if (failed.isNotEmpty) {
        _error = tr('Could not sync {n} item(s): {first}',
            {'n': failed.length, 'first': failed.first});
      } else {
        ok = true;
        ProblemCenter.instance.clear(_problemId);
      }
      _lastSync = DateTime.now();
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kLast, _lastSync!.millisecondsSinceEpoch);
    } on SyncException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = '$e';
    } finally {
      if (_error != null) _report(_error!);
      _running = false;
      notifyListeners();
      if (_again) {
        _again = false;
        schedule();
      } else if (!ok && _enabled) {
        // Nothing else would bring the edits made offline across until the
        // next edit or the app coming back to the front.
        final wait = _retryIn ?? retryFirst;
        _retryIn = wait * 2 > retryMax ? retryMax : wait * 2;
        _timer?.cancel();
        _timer = Timer(wait, syncNow);
      }
      if (ok) _retryIn = null;
    }
  }

  static const _problemId = 'sync-error';
  bool _conflicted = false;

  void _fail(String message) {
    _error = message;
    _report(message);
    notifyListeners();
  }

  /// Sync trouble is shown on the status line, not just on a button's
  /// tooltip (an iPad has no hover).
  void _report(String message) {
    ProblemCenter.instance.report(Problem(
      id: _problemId,
      source: 'sync',
      message: tr('The notebook could not be synced: {reason}', {'reason': message}),
      level: ProblemLevel.problem,
      actionLabel: tr('Try again'),
      action: syncNow,
    ));
  }

  /// Forgets what was synchronised, e.g. after switching to another server,
  /// so everything is compared and uploaded afresh.
  Future<void> reset() async {
    _meta.clear();
    ProblemCenter.instance.clear(_problemId);
    await _store?.clearSyncMeta();
    _lastSync = null;
    notifyListeners();
  }

  /// Registers local items that predate sync. They get time 0, so anything
  /// edited elsewhere wins over them, but they are uploaded if the server
  /// doesn't have them.
  Future<void> _track() async {
    for (final a in _adapters.values) {
      for (final k in await a.keys()) {
        final id = '${a.prefix}/$k';
        if (_meta.containsKey(id)) continue;
        await _setMeta(id, const SyncMeta(updatedAt: 0, dirty: true));
      }
    }
  }

  (SyncAdapter, String)? _split(String id) {
    final i = id.indexOf('/');
    if (i <= 0) return null;
    final a = _adapters[id.substring(0, i)];
    return a == null ? null : (a, id.substring(i + 1));
  }

  /// Downloads what is new on the server. Returns the ids that failed.
  Future<List<String>> _pull(SyncBackend b, Map<String, String> remote) async {
    final failed = <String>[];
    final todo = [
      for (final e in remote.entries)
        if (_split(e.key) != null && _meta[e.key]?.remoteVersion != e.value)
          e.key,
    ];
    var changed = false;
    for (var i = 0; i < todo.length; i += 4) {
      final chunk = todo.skip(i).take(4);
      final items = await Future.wait([
        for (final id in chunk)
          b.read(id).then<RemoteItem?>((v) => v).catchError((_) {
            failed.add(id);
            return null;
          }),
      ]);
      for (final item in items) {
        if (item == null) continue;
        final version = remote[item.id]!;
        final local = _meta[item.id];
        try {
          if (await _take(item, version, local)) changed = true;
        } catch (_) {
          failed.add(item.id);
        }
      }
    }
    if (changed) applied.value++;
    return failed;
  }

  /// Settles one item whose server version differs from what we last saw.
  /// Returns whether local data changed.
  Future<bool> _take(RemoteItem item, String version, SyncMeta? local) async {
    final (adapter, key) = _split(item.id)!;

    Future<void> adopt() async {
      await adapter.write(key, item.deleted ? null : item.data);
      final now = _meta[item.id];
      await _setMeta(
          item.id,
          identical(now, local)
              ? SyncMeta(updatedAt: item.updatedAt, remoteVersion: version)
              // Edited here while it was being applied: that edit still has
              // to go up.
              : now!.copyWith(remoteVersion: version));
    }

    if (local == null || !local.dirty) {
      // Nothing of ours to lose: the server's copy wins, whatever the clocks
      // say (another device's clock may be behind).
      // Equal times don't prove it is the same edit (two skewed clocks can
      // agree), so compare the content too.
      if (local != null &&
          local.updatedAt == item.updatedAt &&
          _same(await adapter.read(key), item.deleted ? null : item.data)) {
        await _setMeta(item.id, local.copyWith(remoteVersion: version));
        return false;
      }
      await adopt();
      return true;
    }

    final mine = await adapter.read(key);
    final theirs = item.deleted ? null : item.data;
    if (_same(mine, theirs)) {
      await _setMeta(
          item.id,
          SyncMeta(
              updatedAt: local.updatedAt > item.updatedAt ? local.updatedAt : item.updatedAt,
              remoteVersion: version));
      return false;
    }
    if (theirs == null) {
      // Deleted elsewhere, edited here: the edit survives and goes back up.
      await _setMeta(item.id, _supersede(local, item, version));
      return false;
    }
    if (mine == null) {
      // Deleted here, edited elsewhere: the edit survives.
      await adopt();
      return true;
    }
    final joined = adapter.merge(key, mine, theirs);
    if (joined == null) {
      // Can't be joined: the newer edit wins, whole.
      if (item.updatedAt > local.updatedAt) {
        await adopt();
        return true;
      }
      await _setMeta(item.id, _supersede(local, item, version));
      return false;
    }
    final upTo = (local.updatedAt > item.updatedAt ? local.updatedAt : item.updatedAt);
    if (_same(joined, theirs)) {
      // Ours was already inside the server's copy.
      await adapter.write(key, joined);
      await _setMeta(item.id, SyncMeta(updatedAt: upTo, remoteVersion: version));
      return true;
    }
    if (!_same(joined, mine)) await adapter.write(key, joined);
    await _setMeta(item.id,
        SyncMeta(updatedAt: upTo + 1, dirty: true, remoteVersion: version));
    return !_same(joined, mine);
  }

  /// Our edit stays and goes up over the server's different copy: it gets a
  /// time of its own, later than the one it replaces.
  SyncMeta _supersede(SyncMeta local, RemoteItem item, String version) => SyncMeta(
      updatedAt: (local.updatedAt > item.updatedAt ? local.updatedAt : item.updatedAt) + 1,
      dirty: true,
      remoteVersion: version);

  static bool _same(Uint8List? a, Uint8List? b) {
    if (a == null || b == null) return a == null && b == null;
    return listEquals(a, b);
  }

  /// Uploads local edits. Returns the ids that failed.
  Future<List<String>> _push(SyncBackend b, Map<String, String> remote) async {
    final failed = <String>[];
    // An item we had uploaded that vanished from the server goes up again.
    for (final e in _meta.entries.toList()) {
      if (e.value.remoteVersion != null && !remote.containsKey(e.key)) {
        await _setMeta(e.key, e.value.copyWith(dirty: true, clearVersion: true));
      }
    }
    final ids = [
      for (final e in _meta.entries)
        if (e.value.dirty && _split(e.key) != null) e.key,
    ];
    for (final id in ids) {
      final sent = _meta[id]!;
      try {
        final (adapter, key) = _split(id)!;
        final data = await adapter.read(key);
        final version = await b.write(
            RemoteItem(
              id: id,
              updatedAt: sent.updatedAt,
              deleted: data == null,
              data: data ?? Uint8List(0),
            ),
            expected: sent.remoteVersion);
        final now = _meta[id]!;
        // Edited again while uploading: stays dirty for the next round.
        await _setMeta(
            id,
            now.updatedAt == sent.updatedAt
                ? SyncMeta(updatedAt: now.updatedAt, remoteVersion: version)
                : now.copyWith(remoteVersion: version));
      } on SyncConflict {
        // Someone else wrote first: read their copy on the next round.
        _conflicted = true;
      } on SyncException catch (e) {
        if (e.fatal) rethrow; // refused outright, no point continuing
        failed.add('$id (${e.message})');
      } catch (_) {
        failed.add(id);
      }
    }
    return failed;
  }

  Future<void> _setMeta(String id, SyncMeta m) async {
    _meta[id] = m;
    // A failed save keeps the meta in memory and is retried (and shown).
    await SaveGuard.instance
        .run('syncmeta/$id', () => _store!.saveSyncMeta(id, _meta[id] ?? m));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
