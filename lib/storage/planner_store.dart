import 'dart:async';
import 'dart:io' show Directory;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
// ignore: unnecessary_import
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'web_factory_stub.dart'
    if (dart.library.js_interop) 'web_factory_web.dart';

/// Permanent local storage for the user's own planner data (notes and day
/// colours), backed by SQLite. Device-calendar events are not stored here.
class PlannerStore {
  PlannerStore._(this._db);

  final Database _db;

  static const _inkTable =
      'CREATE TABLE ink (key TEXT PRIMARY KEY, data BLOB NOT NULL)';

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
      version: 2,
      onCreate: (db, _) async {
        await db.execute(
            'CREATE TABLE notes (key TEXT PRIMARY KEY, text TEXT NOT NULL)');
        await db.execute(
            'CREATE TABLE day_colors (key TEXT PRIMARY KEY, color INTEGER NOT NULL)');
        await db.execute(_inkTable);
      },
      onUpgrade: (db, from, _) async {
        if (from < 2) await db.execute(_inkTable);
      },
    );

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
      _store.saveNote(key, value);
    });
  }

  /// Writes any pending edits immediately (e.g. when the app is backgrounded).
  Future<void> flush() async {
    final pending = _timers.keys.toList();
    for (final k in pending) {
      _timers.remove(k)?.cancel();
      await _store.saveNote(k, _data[k] ?? '');
    }
  }
}
