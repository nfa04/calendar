import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:pen_ink/pen_ink.dart';

import '../ink_book.dart';
import '../notes_book.dart';
import '../page_themes.dart';
import '../photos.dart';
import '../storage/planner_store.dart';
import 'sync_engine.dart';

/// Handwriting, one item per day or page.
class InkSyncAdapter extends SyncAdapter {
  @override
  String get prefix => 'ink';
  @override
  Future<List<String>> keys() async => InkBook.instance.keys.toList();
  @override
  Future<Uint8List?> read(String key) async => InkBook.instance.encoded(key);
  @override
  Future<void> write(String key, Uint8List? data) =>
      InkBook.instance.applyRemote(key, data);
  @override
  Future<void> flush() => InkBook.instance.flush();
  @override
  Uint8List? merge(String key, Uint8List local, Uint8List remote) =>
      InkCodec.encode(InkBook.joinStrokes(InkCodec.decode(local), InkCodec.decode(remote)));
}

/// Typed notes.
class NoteSyncAdapter extends SyncAdapter {
  NoteSyncAdapter(this.notes);
  final Notes notes;

  @override
  String get prefix => 'note';
  @override
  Future<List<String>> keys() async => notes.keys.toList();
  @override
  Future<Uint8List?> read(String key) async {
    final t = notes[key];
    return t == null || t.isEmpty ? null : utf8.encode(t);
  }

  @override
  Future<void> write(String key, Uint8List? data) =>
      notes.applyRemote(key, data == null ? null : utf8.decode(data));
  @override
  Future<void> flush() => notes.flush();
  @override
  Uint8List? merge(String key, Uint8List local, Uint8List remote) =>
      Uint8List.fromList(utf8.encode(mergeNoteTexts(utf8.decode(local), utf8.decode(remote))));
}

/// Day colours.
class ColorSyncAdapter extends SyncAdapter {
  ColorSyncAdapter(this.store, this.colors);
  final PlannerStore store;
  final Map<String, int> colors;

  @override
  String get prefix => 'color';
  @override
  Future<List<String>> keys() => store.dayColorKeys();
  @override
  Future<Uint8List?> read(String key) async {
    final c = colors[key];
    return c == null ? null : utf8.encode('$c');
  }

  @override
  Future<void> write(String key, Uint8List? data) async {
    final c = data == null ? null : int.tryParse(utf8.decode(data));
    if (c == null) {
      colors.remove(key);
    } else {
      colors[key] = c;
    }
    await store.saveDayColor(key, c);
  }
}

/// Where each photo sits.
class PhotoMetaSyncAdapter extends SyncAdapter {
  @override
  String get prefix => 'pmeta';
  @override
  Future<List<String>> keys() async => PhotoBook.instance.metaKeys.toList();
  @override
  Future<Uint8List?> read(String key) async {
    final j = PhotoBook.instance.metaJson(key);
    return j == null ? null : utf8.encode(j);
  }

  @override
  Future<void> write(String key, Uint8List? data) =>
      PhotoBook.instance.applyMeta(key, data);
}

/// The pictures themselves.
class PhotoSyncAdapter extends SyncAdapter {
  @override
  String get prefix => 'photo';
  @override
  bool get neverEdited => true;
  @override
  Future<List<String>> keys() => PhotoBook.instance.pictureKeys();
  @override
  Future<Uint8List?> read(String key) => PhotoBook.instance.pictureBytes(key);
  @override
  Future<void> write(String key, Uint8List? data) =>
      PhotoBook.instance.applyPicture(key, data);
}

/// Notes pages (their paper and order).
class PageSyncAdapter extends SyncAdapter {
  @override
  String get prefix => 'npage';
  @override
  Future<List<String>> keys() async => NotesBook.instance.keys.toList();
  @override
  Future<Uint8List?> read(String key) async {
    final j = NotesBook.instance.json(key);
    return j == null ? null : utf8.encode(j);
  }

  @override
  Future<void> write(String key, Uint8List? data) =>
      NotesBook.instance.applyRemote(key, data);
}

/// The picture chosen for a week or month.
class ThemeSyncAdapter extends SyncAdapter {
  @override
  String get prefix => 'theme';
  @override
  Future<List<String>> keys() async => ThemeBook.instance.keys.toList();
  @override
  Future<Uint8List?> read(String key) async {
    final j = ThemeBook.instance.json(key);
    return j == null ? null : utf8.encode(j);
  }

  @override
  Future<void> write(String key, Uint8List? data) =>
      ThemeBook.instance.applyRemote(key, data);
}

/// Wires the sync to the notebook's data. Call once at start-up.
Future<void> setUpSync(PlannerStore store, Notes notes, Map<String, int> dayColors) =>
    SyncEngine.instance.attach(store, [
      InkSyncAdapter(),
      NoteSyncAdapter(notes),
      ColorSyncAdapter(store, dayColors),
      PhotoMetaSyncAdapter(),
      PhotoSyncAdapter(),
      PageSyncAdapter(),
      ThemeSyncAdapter(),
    ]);
