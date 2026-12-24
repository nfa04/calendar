import 'dart:async';
import 'dart:convert';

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

  /// Whether an item, once made, is only ever deleted, never changed.
  bool get neverEdited => false;
}

/// Which of two different notebooks to keep, see [SyncEngine.choose].
enum NotebookCopy { device, account }

/// The account was changed while a sync was talking to it.
class _AccountChanged implements Exception {
  const _AccountChanged();
}

/// Keeps the notebook identical on every device that shares a backend.
///
/// Each item carries a version tag from the server. An item edited here and
/// changed on the server since the last sync is a conflict, found by the tags
/// and not by comparing clocks: the adapter joins the two copies so neither
/// edit is lost, and when it can't the newer edit wins. A copy nobody edited
/// here simply takes the server's. Deleting leaves a tombstone so it
/// propagates too (an edit beats a delete).
///
/// The version tags belong to one account ([SyncBackend.account]). When the
/// notebook moves to another one, everything is compared afresh; if that
/// account holds a notebook that contradicts this one, nothing is synced until
/// the user has said which to keep ([choiceNeeded], [choose]).
///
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

  static const _kEnabled = 'sync_enabled', _kLast = 'sync_last', _kAccount = 'sync_account';

  /// The account [_meta] is about; null before the first sync.
  String? _account;

  /// What the user chose to keep on moving to [_account], for the items not
  /// yet settled with it (no version) and not edited since [_keepAt]. Null
  /// once all are.
  NotebookCopy? _keep;
  int _keepAt = 0;

  /// The account whose notebook differs, until the user has chosen.
  String? _undecided;
  NotebookCopy? _answer;

  /// Whether sync waits for [choose].
  bool get choiceNeeded => _undecided != null && _answer == null;

  /// Shows the question. Set by the app.
  Future<void> Function()? ask;

  /// Keeps [copy] where the notebooks differ, and syncs.
  Future<void> choose(NotebookCopy copy) async {
    if (_undecided == null) return;
    _answer = copy;
    await syncNow();
  }

  Future<void> _saveAccount() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAccount,
        jsonEncode({'id': _account, 'keep': ?_keep?.name, 'at': _keepAt}));
  }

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
    final about = p.getString(_kAccount);
    if (about != null) {
      final j = jsonDecode(about) as Map<String, dynamic>;
      _account = j['id'] as String?;
      _keep = NotebookCopy.values.asNameMap()[j['keep']];
      _keepAt = j['at'] as int? ?? 0;
    }
  }

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kEnabled, v);
    _error = null;
    _undecided = _answer = null;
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
    if (_undecided != b.account) _undecided = _answer = null;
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
    if (choiceNeeded) {
      _fail(_differs);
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
      final account = b.account;
      if (account != null && _account == null) {
        _account = account;
        await _saveAccount();
      }
      await b.prepare();
      if (account != null && account != _account && !await _move(b, account)) {
        throw SyncException(_differs);
      }
      _checkAccount(b);
      // A write refused because another device got in first is retried after
      // reading its copy; a few rounds are plenty.
      var failed = <String>[];
      final sent = <String>{};
      for (var round = 0; round < 4; round++) {
        _conflicted = _unfinished = false;
        final remote = await b.list();
        _checkAccount(b);
        await _track();
        failed = await _pull(b, remote);
        final unsent = await _push(b, remote, sent);
        // What couldn't be read but was replaced by our copy is fine now.
        failed = [...failed.where((id) => !sent.contains(id)), ...unsent];
        if (!_conflicted) break;
      }
      if (_conflicted) {
        failed.add(tr('another device kept changing it'));
      }
      if (failed.isNotEmpty) {
        _error = tr('Could not sync {n} item(s): {first}',
            {'n': failed.length, 'first': failed.first});
      } else if (!_unfinished) {
        ok = true;
        ProblemCenter.instance.clear(_problemId);
        if (_keep != null) {
          _keep = null;
          await _saveAccount();
        }
      }
      _lastSync = DateTime.now();
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kLast, _lastSync!.millisecondsSinceEpoch);
    } on _AccountChanged {
      _again = true; // Start over with the new one.
    } on SyncException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = '$e';
    } finally {
      if (_error != null) _report(_error!);
      _running = false;
      notifyListeners();
      if (choiceNeeded) {
        _again = false;
        unawaited(ask?.call());
      } else if (_again) {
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

  /// Another device is in the middle of uploading an item: nothing is wrong,
  /// but this sync has to be run again to get it.
  bool _unfinished = false;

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
      actionLabel: choiceNeeded ? tr('Choose…') : tr('Try again'),
      action: choiceNeeded ? () async => ask?.call() : syncNow,
    ));
  }

  static String get _differs =>
      tr('This account holds a different notebook. Choose which one to keep.');

  /// The answers of another account than [_meta] is about must not be used.
  void _checkAccount(SyncBackend b) {
    final now = b.account;
    if (now != null ? now != _account : !b.ready) throw const _AccountChanged();
  }

  /// Moves the notebook to [account]. False: the user must choose first.
  /// Until then the records stay those of the old account, so going back to
  /// it changes nothing.
  Future<bool> _move(SyncBackend b, String account) async {
    if (_answer == null && await _contradicts(b)) {
      if (b.account != account) throw const _AccountChanged();
      _undecided = account;
      return false;
    }
    if (b.account != account) throw const _AccountChanged();
    // Times and deletions stay: they say what happened here.
    for (final e in _meta.entries.toList()) {
      _meta[e.key] = e.value.copyWith(dirty: true, clearVersion: true);
    }
    await _store!.unsyncAll();
    _account = account;
    _keep = _answer;
    _keepAt = _clock();
    _undecided = _answer = null;
    await _saveAccount();
    _lastSync = null;
    return true;
  }

  /// Whether the notebook in [b] has an item that can be neither added to
  /// this one nor joined with it.
  Future<bool> _contradicts(SyncBackend b) async {
    final both = <String>[];
    for (final id in (await b.list()).keys) {
      final (adapter, key) = _split(id) ?? (null, '');
      if (adapter == null) continue;
      final here = await adapter.read(key) != null;
      if (here ? !adapter.neverEdited : _meta.containsKey(id)) both.add(id);
    }
    for (var i = 0; i < both.length; i += 4) {
      final found = await Future.wait([
        for (final id in both.skip(i).take(4)) _contradictory(b, id),
      ]);
      if (found.contains(true)) return true;
    }
    return false;
  }

  Future<bool> _contradictory(SyncBackend b, String id) async {
    final RemoteItem? item;
    try {
      item = await b.read(id);
    } on SyncException catch (e) {
      if (e.fatal) rethrow;
      return false; // Unreadable: the sync itself says so.
    }
    if (item == null) return false;
    final (adapter, key) = _split(id)!;
    final mine = await adapter.read(key), theirs = item.deleted ? null : item.data;
    if (_same(mine, theirs)) return false;
    return mine == null || theirs == null || adapter.merge(key, mine, theirs) == null;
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
    final abandoned = <String>[];
    for (var i = 0; i < todo.length; i += 4) {
      final chunk = todo.skip(i).take(4);
      final items = await Future.wait([
        for (final id in chunk)
          b.read(id).then<RemoteItem?>((v) => v).catchError((Object e) {
            if (e is! SyncIncomplete) {
              failed.add(id);
            } else if (e.abandoned) {
              abandoned.add(id);
            } else {
              _unfinished = true;
            }
            return null;
          }),
      ]);
      _checkAccount(b);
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
    for (final id in abandoned) {
      // Our copy, or that we deleted it, goes up in its place, with the time
      // it has: should the other device come back, its edit is still newer.
      // Without either there is nothing to be done here, now or later.
      final local = _meta[id];
      if (local != null) {
        await _setMeta(id, local.copyWith(dirty: true, remoteVersion: remote[id]));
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
    final joined = mine == null || theirs == null ? null : adapter.merge(key, mine, theirs);
    if (joined == null &&
        _keep != null &&
        local.remoteVersion == null &&
        local.updatedAt <= _keepAt) {
      // The user said which notebook to keep.
      if (_keep == NotebookCopy.account) {
        await adopt();
        return true;
      }
      await _setMeta(item.id, _supersede(local, item, version));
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

  /// Uploads local edits, adding the ids to [done]. Returns the ones that
  /// failed.
  Future<List<String>> _push(
      SyncBackend b, Map<String, String> remote, Set<String> done) async {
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
      _checkAccount(b);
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
        done.add(id);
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
