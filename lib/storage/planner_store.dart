import 'dart:async';
import 'dart:io' show Directory;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
// ignore: unnecessary_import
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../l10n.dart';
import '../sync/save_guard.dart';
import '../sync/sync_engine.dart';
import 'web_factory_stub.dart'
    if (dart.library.js_interop) 'web_factory_web.dart';

/// What the sync knows about one item: when it was last edited here, whether
/// that edit still has to go to the server, and the server's version tag of
/// the copy we last saw.
class SyncMeta {
  const SyncMeta({required this.updatedAt, this.dirty = false, this.remoteVersion});
  final int updatedAt;
  final bool dirty;
  final String? remoteVersion;

  SyncMeta copyWith({int? updatedAt, bool? dirty, String? remoteVersion, bool clearVersion = false}) =>
      SyncMeta(
        updatedAt: updatedAt ?? this.updatedAt,
        dirty: dirty ?? this.dirty,
        remoteVersion: clearVersion ? null : remoteVersion ?? this.remoteVersion,
      );
}

/// Permanent local storage for the user's own planner data (notes and day
/// colours), backed by SQLite. Device-calendar events are not stored here.
class PlannerStore {
  PlannerStore._(this._db);

  final Database _db;

  static const _inkTable =
      'CREATE TABLE IF NOT EXISTS ink (key TEXT PRIMARY KEY, data BLOB NOT NULL)';

  static Future<PlannerStore> open({String? path}) async {
    if (path != null) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      return PlannerStore._(await _openAt(path));
    }
    if (kIsWeb) {
      databaseFactory = webDatabaseFactory();
      return PlannerStore._(await _openAt('planner.db'));
    }
    final String dbPath;
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      dbPath = p.join(await getDatabasesPath(), 'planner.db');
    } else {
      // Desktop uses the FFI implementation of sqflite.
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dir = await getApplicationSupportDirectory();
      await Directory(dir.path).create(recursive: true);
      dbPath = p.join(dir.path, 'planner.db');
    }
    return PlannerStore._(await _openAt(dbPath));
  }

  static Future<Database> _openAt(String path) => openDatabase(
      path,
      // An in-memory database is private to whoever opened it (tests open
      // one each; sharing would leak waiting changes from one to the next).
      singleInstance: path != inMemoryDatabasePath,
      version: 6,
      onCreate: (db, _) async {
        await db.execute(
            'CREATE TABLE IF NOT EXISTS notes (key TEXT PRIMARY KEY, text TEXT NOT NULL)');
        await db.execute(
            'CREATE TABLE IF NOT EXISTS day_colors (key TEXT PRIMARY KEY, color INTEGER NOT NULL)');
        await db.execute(_inkTable);
        for (final t in _v3Tables) {
          await db.execute(t);
        }
        await db.execute(_themeTable);
        for (final t in _v5Tables) {
          await db.execute(t);
        }
        for (final t in _v6Tables) {
          await db.execute(t);
        }
      },
      onUpgrade: (db, from, _) async {
        if (from < 2) await db.execute(_inkTable);
        if (from < 3) {
          for (final t in _v3Tables) {
            await db.execute(t);
          }
        }
        if (from < 4) await db.execute(_themeTable);
        if (from < 5) {
          for (final t in _v5Tables) {
            await db.execute(t);
          }
        }
        if (from < 6) {
          for (final t in _v6Tables) {
            await db.execute(t);
          }
        }
      },
    );

  /// A copy of the events of online calendars (Google, CalDAV), so the
  /// planner still shows them without a connection, and the changes made
  /// meanwhile, waiting to be sent. [source] is the account kind.
  static const _v5Tables = [
    'CREATE TABLE IF NOT EXISTS event_cache (source TEXT NOT NULL, start INTEGER NOT NULL, '
        '"end" INTEGER NOT NULL, json TEXT NOT NULL)',
    'CREATE INDEX IF NOT EXISTS event_cache_range ON event_cache (source, start)',
    'CREATE TABLE IF NOT EXISTS outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, '
        'source TEXT NOT NULL, json TEXT NOT NULL)',
  ];

  /// Calendar changes that reached the server but that no read has brought
  /// back yet (`sent`), and waiting changes the server refused (`failed`).
  static const _v6Tables = [
    'CREATE TABLE IF NOT EXISTS sent (seq INTEGER PRIMARY KEY AUTOINCREMENT, '
        'source TEXT NOT NULL, json TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS failed (seq INTEGER PRIMARY KEY AUTOINCREMENT, '
        'source TEXT NOT NULL, json TEXT NOT NULL)',
  ];

  // --- Offline calendar ------------------------------------------------------

  /// Replaces the saved events of [source] that overlap [from, to) with
  /// [events] (start and end in ms, and the event as JSON).
  Future<void> replaceCachedEvents(String source, DateTime from, DateTime to,
          List<(int, int, String)> events) =>
      _db.transaction((tx) async {
        final f = from.millisecondsSinceEpoch, t = to.millisecondsSinceEpoch;
        await tx.delete('event_cache',
            where: 'source = ? AND start < ? AND ("end" > ? OR start >= ?)',
            whereArgs: [source, t, f, f]);
        final batch = tx.batch();
        for (final (s, e, json) in events) {
          batch.insert('event_cache', {'source': source, 'start': s, 'end': e, 'json': json});
        }
        await batch.commit(noResult: true);
      });

  /// Saved events of [source] overlapping [from, to), as JSON.
  Future<List<String>> cachedEvents(String source, DateTime from, DateTime to) async {
    final f = from.millisecondsSinceEpoch, t = to.millisecondsSinceEpoch;
    return [
      for (final r in await _db.query('event_cache',
          columns: ['json'],
          where: 'source = ? AND start < ? AND ("end" > ? OR start >= ?)',
          whereArgs: [source, t, f, f]))
        r['json'] as String,
    ];
  }

  /// Forgets the saved events and the sent-but-not-read-back changes of
  /// [source] (another account was set up). The waiting and the refused
  /// changes are the user's own work and are never deleted here.
  Future<void> clearCalendarCache(String source) async {
    await _db.delete('event_cache', where: 'source = ?', whereArgs: [source]);
    await _db.delete('sent', where: 'source = ?', whereArgs: [source]);
  }

  /// Changes that were sent but not confirmed by a read yet: (seq, JSON).
  Future<List<(int, String)>> loadSent(String source) => _rows('sent', source);

  Future<int> addSent(String source, String json) =>
      _db.insert('sent', {'source': source, 'json': json});

  Future<void> updateSent(int seq, String json) =>
      _db.update('sent', {'json': json}, where: 'seq = ?', whereArgs: [seq]);

  Future<void> removeSent(int seq) =>
      _db.delete('sent', where: 'seq = ?', whereArgs: [seq]);

  /// Changes the server refused, kept until she decides: (seq, JSON).
  Future<List<(int, String)>> loadFailed(String source) => _rows('failed', source);

  Future<int> addFailed(String source, String json) =>
      _db.insert('failed', {'source': source, 'json': json});

  Future<void> updateFailed(int seq, String json) =>
      _db.update('failed', {'json': json}, where: 'seq = ?', whereArgs: [seq]);

  Future<void> removeFailed(int seq) =>
      _db.delete('failed', where: 'seq = ?', whereArgs: [seq]);

  Future<List<(int, String)>> _rows(String table, String source) async => [
        for (final r in await _db.query(table,
            where: 'source = ?', whereArgs: [source], orderBy: 'seq'))
          (r['seq'] as int, r['json'] as String),
      ];

  /// Changes waiting to be sent, oldest first: (sequence number, JSON).
  Future<List<(int, String)>> loadOutbox(String source) async => [
        for (final r in await _db.query('outbox',
            where: 'source = ?', whereArgs: [source], orderBy: 'seq'))
          (r['seq'] as int, r['json'] as String),
      ];

  Future<int> addToOutbox(String source, String json) =>
      _db.insert('outbox', {'source': source, 'json': json});

  Future<void> updateOutbox(int seq, String json) =>
      _db.update('outbox', {'json': json}, where: 'seq = ?', whereArgs: [seq]);

  Future<void> removeFromOutbox(int seq) =>
      _db.delete('outbox', where: 'seq = ?', whereArgs: [seq]);

  /// The picture chosen for a week or a month (which photo, as JSON).
  static const _themeTable =
      'CREATE TABLE IF NOT EXISTS themes (key TEXT PRIMARY KEY, meta TEXT NOT NULL)';

  Future<Map<String, String>> loadThemes() async => {
        for (final r in await _db.query('themes'))
          r['key'] as String: r['meta'] as String,
      };

  Future<void> saveTheme(String key, String? meta) async {
    if (meta == null) {
      await _db.delete('themes', where: 'key = ?', whereArgs: [key]);
    } else {
      await _db.insert('themes', {'key': key, 'meta': meta},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Photos (placement as JSON, picture apart so moving one is cheap),
  /// notes pages, and the bookkeeping of what has been synchronised.
  static const _v3Tables = [
    'CREATE TABLE IF NOT EXISTS photos (id TEXT PRIMARY KEY, meta TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS photo_data (id TEXT PRIMARY KEY, data BLOB NOT NULL)',
    'CREATE TABLE IF NOT EXISTS note_pages (id TEXT PRIMARY KEY, meta TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS sync_meta (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL, '
        'dirty INTEGER NOT NULL, remote_version TEXT)',
  ];

  // --- Photos and notes pages --------------------------------------------

  Future<Map<String, String>> loadPhotoMeta() async => {
        for (final r in await _db.query('photos'))
          r['id'] as String: r['meta'] as String,
      };

  /// Saves a photo's placement; null deletes the photo and its picture.
  Future<void> savePhotoMeta(String id, String? meta) async {
    if (meta == null) {
      await _db.delete('photos', where: 'id = ?', whereArgs: [id]);
      await _db.delete('photo_data', where: 'id = ?', whereArgs: [id]);
    } else {
      await _db.insert('photos', {'id': id, 'meta': meta},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<Uint8List?> loadPhotoData(String id) async {
    final r = await _db.query('photo_data',
        columns: ['data'], where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : r.first['data'] as Uint8List;
  }

  Future<void> savePhotoData(String id, Uint8List? data) async {
    if (data == null) {
      await _db.delete('photo_data', where: 'id = ?', whereArgs: [id]);
    } else {
      await _db.insert('photo_data', {'id': id, 'data': data},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<List<String>> photoDataIds() async => [
        for (final r in await _db.query('photo_data', columns: ['id']))
          r['id'] as String,
      ];

  Future<Map<String, String>> loadPages() async => {
        for (final r in await _db.query('note_pages'))
          r['id'] as String: r['meta'] as String,
      };

  Future<void> savePage(String id, String? meta) async {
    if (meta == null) {
      await _db.delete('note_pages', where: 'id = ?', whereArgs: [id]);
    } else {
      await _db.insert('note_pages', {'id': id, 'meta': meta},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  // --- Sync bookkeeping ----------------------------------------------------

  Future<Map<String, SyncMeta>> loadSyncMeta() async => {
        for (final r in await _db.query('sync_meta'))
          r['id'] as String: SyncMeta(
            updatedAt: r['updated_at'] as int,
            dirty: (r['dirty'] as int) != 0,
            remoteVersion: r['remote_version'] as String?,
          ),
      };

  Future<void> saveSyncMeta(String id, SyncMeta m) =>
      _db.insert(
          'sync_meta',
          {
            'id': id,
            'updated_at': m.updatedAt,
            'dirty': m.dirty ? 1 : 0,
            'remote_version': m.remoteVersion,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);

  /// Everything still has to be compared with a server never synced with. The
  /// times and deletions stay.
  Future<void> unsyncAll() =>
      _db.update('sync_meta', {'dirty': 1, 'remote_version': null});

  // --- Key listings, so the sync can find what exists ----------------------

  Future<List<String>> noteKeys() async => [
        for (final r in await _db.query('notes', columns: ['key']))
          r['key'] as String,
      ];
  Future<List<String>> dayColorKeys() async => [
        for (final r in await _db.query('day_colors', columns: ['key']))
          r['key'] as String,
      ];
  Future<List<String>> inkKeys() async => [
        for (final r in await _db.query('ink', columns: ['key']))
          r['key'] as String,
      ];

  Future<Map<String, String>> loadNotes() async => {
        for (final r in await _db.query('notes'))
          r['key'] as String: r['text'] as String,
      };

  Future<Map<String, int>> loadDayColors() async => {
        for (final r in await _db.query('day_colors'))
          r['key'] as String: r['color'] as int,
      };

  /// Saves a note; empty text deletes the row.
  Future<void> saveNote(String key, String text) async {
    if (text.isEmpty) {
      await _db.delete('notes', where: 'key = ?', whereArgs: [key]);
    } else {
      await _db.insert('notes', {'key': key, 'text': text},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Saves a day colour; null clears it.
  Future<void> saveDayColor(String key, int? color) async {
    if (color == null) {
      await _db.delete('day_colors', where: 'key = ?', whereArgs: [key]);
    } else {
      await _db.insert('day_colors', {'key': key, 'color': color},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Handwriting, one encoded blob per section key.
  Future<Map<String, Uint8List>> loadInk() async => {
        for (final r in await _db.query('ink'))
          r['key'] as String: r['data'] as Uint8List,
      };

  /// Saves a section's ink; null deletes the row.
  Future<void> saveInk(String key, Uint8List? data) async {
    if (data == null) {
      await _db.delete('ink', where: 'key = ?', whereArgs: [key]);
    } else {
      await _db.insert('ink', {'key': key, 'data': data},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> close() => _db.close();
}

/// In-memory view of the notes that writes changes through to [PlannerStore],
/// debounced so typing doesn't hit the database on every keystroke.
class Notes {
  Notes(this._store, Map<String, String> initial) : _data = {...initial};

  final PlannerStore _store;
  final Map<String, String> _data;
  final Map<String, Timer> _timers = {};

  static const _debounce = Duration(milliseconds: 500);

  String? operator [](String key) => _data[key];

  void operator []=(String key, String value) {
    _data[key] = value;
    _timers[key]?.cancel();
    _timers[key] = Timer(_debounce, () {
      _timers.remove(key);
      _save(key);
    });
  }

  /// Saves the note as it is now. A failed save keeps the text in memory and
  /// is retried, and reported (see [SaveGuard]).
  Future<void> _save(String key) async {
    SyncEngine.instance.touch('note/$key');
    await SaveGuard.instance
        .run('note/$key', () => _store.saveNote(key, _data[key] ?? ''));
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get keys => _data.keys;

  /// Takes over a note another device wrote; null removes it. Keystrokes not
  /// saved yet are not dropped: both texts are kept (see [mergeNoteTexts]).
  Future<void> applyRemote(String key, String? text) async {
    final typing = _timers.remove(key)?..cancel();
    var next = text ?? '';
    if (typing != null) {
      next = mergeNoteTexts(_data[key] ?? '', next);
    }
    if (next.isEmpty) {
      _data.remove(key);
    } else {
      _data[key] = next;
    }
    if (typing != null) SyncEngine.instance.touch('note/$key');
    await SaveGuard.instance.run('note/$key', () => _store.saveNote(key, _data[key] ?? ''));
  }

  /// Writes any pending edits immediately (e.g. when the app is backgrounded).
  Future<void> flush() async {
    final pending = _timers.keys.toList();
    for (final k in pending) {
      _timers.remove(k)?.cancel();
      await _save(k);
    }
  }
}

/// Joins two texts of one note that were both edited: if one holds the other
/// it is the result, otherwise both are kept with a marker line between.
String mergeNoteTexts(String local, String remote) {
  if (local == remote || remote.isEmpty || local.contains(remote)) return local;
  if (local.isEmpty || remote.contains(local)) return remote;
  return '$local\n\n— ${tr('Also written on another device at the same time')} —\n\n$remote';
}
