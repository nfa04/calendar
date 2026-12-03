import 'dart:io';

import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  // An older build opening a newer database lowers its version number and
  // leaves the newer tables in place; the next newer build then upgraded
  // again and stopped on "table sent already exists" (seen on Linux, where
  // a source build and an older one shared ~/.local/share).
  for (final older in [1, 5]) {
    test('opens a database an older build marked as version $older', () async {
      final dir = Directory.systemTemp.createTempSync('planner_store');
      addTearDown(() => deleteTempDir(dir));
      final path = '${dir.path}/planner.db';

      var store = await PlannerStore.open(path: path);
      await store.saveNote('2026-12-03', 'kept');
      await store.addSent('google', '{}');
      await store.close();

      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.setVersion(older);
      await raw.close();

      store = await PlannerStore.open(path: path);
      expect((await store.loadNotes())['2026-12-03'], 'kept');
      expect(await store.loadSent('google'), hasLength(1));
      await store.close();
    });
  }
}
