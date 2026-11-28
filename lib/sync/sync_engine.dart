import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../storage/planner_store.dart';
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
}

/// Keeps the notebook identical on every device that shares a backend.
///
/// Each item carries the time of its last edit; when two copies differ the
/// newer one wins, whole. Deleting leaves a tombstone so it propagates too.
/// Local edits call [touch]; a sync runs shortly afterwards, when the app
/// opens, and on demand.
class SyncEngine extends ChangeNotifier {
  SyncEngine({
    this.debounce = const Duration(seconds: 6),
    this.retryFirst = const Duration(seconds: 30),
    this.retryMax = const Duration(minutes: 15),
  });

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
    notifyListeners();
    if (v) syncNow();
  }

  /// Records a local edit of [id] (`prefix/key`), for the next sync.
  void touch(String id) {
    final store = _store;
    if (store == null) return;
    final old = _meta[id];
    final now = DateTime.now().millisecondsSinceEpoch;
    final m = SyncMeta(
      updatedAt: old == null || now > old.updatedAt ? now : old.updatedAt + 1,
      dirty: true,
      remoteVersion: old?.remoteVersion,
    );
    _meta[id] = m;
    store.saveSyncMeta(id, m);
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
      _error = tr('No account to sync with.');
      notifyListeners();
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
      final remote = await b.list();
      await _track();
      final failed = await _pull(b, remote);
      failed.addAll(await _push(b, remote));
      if (failed.isNotEmpty) {
        _error = tr('Could not sync {n} item(s): {first}',
            {'n': failed.length, 'first': failed.first});
      } else {
        ok = true;
      }
      _lastSync = DateTime.now();
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kLast, _lastSync!.millisecondsSinceEpoch);
    } on SyncException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = '$e';
    } finally {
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

  /// Forgets what was synchronised, e.g. after switching to another server,
  /// so everything is compared and uploaded afresh.
  Future<void> reset() async {
    _meta.clear();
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
        final m = const SyncMeta(updatedAt: 0, dirty: true);
        _meta[id] = m;
        await _store!.saveSyncMeta(id, m);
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
          if (local == null || item.updatedAt > local.updatedAt) {
            final (adapter, key) = _split(item.id)!;
            await adapter.write(key, item.deleted ? null : item.data);
            changed = true;
            final now = _meta[item.id];
            await _setMeta(
                item.id,
                identical(now, local)
                    ? SyncMeta(updatedAt: item.updatedAt, remoteVersion: version)
                    // Edited here while it was being applied: that edit is
                    // newer and still has to go up.
                    : now!.copyWith(remoteVersion: version));
          } else {
            // Identical, or ours is newer and the server's copy is stale: then
            // it has to go up, even if nothing was edited since the last sync.
            await _setMeta(
                item.id,
                local.copyWith(
                    remoteVersion: version,
                    dirty: item.updatedAt != local.updatedAt));
          }
        } catch (_) {
          failed.add(item.id);
        }
      }
    }
    if (changed) applied.value++;
    return failed;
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
        final version = await b.write(RemoteItem(
          id: id,
          updatedAt: sent.updatedAt,
          deleted: data == null,
          data: data ?? Uint8List(0),
        ));
        final now = _meta[id]!;
        // Edited again while uploading: stays dirty for the next round.
        await _setMeta(
            id,
            now.updatedAt == sent.updatedAt
                ? SyncMeta(updatedAt: now.updatedAt, remoteVersion: version)
                : now.copyWith(remoteVersion: version));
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
    await _store!.saveSyncMeta(id, m);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
