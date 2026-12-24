import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/caldav_sync_backend.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Just enough of a CalDAV server: one event calendar and whatever
/// calendars get created.
class _FakeServer {
  final files = <String, String>{}; // path -> ics
  final etags = <String, int>{};
  bool created = false;
  bool sendPutEtag = true;
  bool down = false;
  int gets = 0, puts = 0;
  var _n = 0;

  static const _ns = 'xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"';

  http.Response _multi(String inner) => http.Response(
      '<?xml version="1.0"?><d:multistatus $_ns>$inner</d:multistatus>', 207);

  String _cal(String href, String name, String comp) =>
      '<d:response><d:href>$href</d:href><d:propstat><d:prop>'
      '<d:displayname>$name</d:displayname>'
      '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype>'
      '<c:supported-calendar-component-set><c:comp name="$comp"/></c:supported-calendar-component-set>'
      '</d:prop></d:propstat></d:response>';

  String _file(String path) =>
      '<d:response><d:href>$path</d:href><d:propstat><d:prop>'
      '<d:getetag>"${etags[path]}"</d:getetag></d:prop></d:propstat></d:response>';

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path;
    switch (r.method) {
      case 'PROPFIND':
        if (path == '/dav/') {
          return _multi(
              '<d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype>'
              '<c:calendar-home-set><d:href>/dav/cals/</d:href></c:calendar-home-set></d:prop></d:propstat></d:response>');
        }
        if (path == '/dav/cals/') {
          return _multi(_cal('/dav/cals/work/', 'Work', 'VEVENT') +
              (created
                  ? _cal('/dav/cals/notebook-data/', 'Notebook data', 'VJOURNAL')
                  : ''));
        }
        if (path == '/dav/cals/notebook-data/') {
          return _multi(files.keys.map(_file).join());
        }
        if (files.containsKey(path)) return _multi(_file(path));
        return http.Response('', 404);
      case 'MKCALENDAR':
        created = true;
        return http.Response('', 201);
      case 'PUT':
        final match = r.headers['If-Match'], none = r.headers['If-None-Match'];
        if (match != null && match != '"${etags[path]}"') {
          return http.Response('', 412);
        }
        if (none == '*' && files.containsKey(path)) return http.Response('', 412);
        puts++;
        files[path] = r.body;
        etags[path] = ++_n;
        return http.Response('', 201,
            headers: sendPutEtag ? {'etag': '"$_n"'} : {});
      case 'GET':
        gets++;
        final f = files[path];
        return f == null
            ? http.Response('', 404)
            : http.Response.bytes(utf8.encode(f), 200,
                headers: {'etag': '"${etags[path]}"'});
    }
    return http.Response('', 405);
  }
}

class _Notes extends SyncAdapter {
  final data = <String, String>{};

  /// Typed but still in the debounce timer, like the app's [Notes].
  final pending = <String, String>{};
  SyncEngine? engine;

  @override
  Future<void> flush() async {
    pending.forEach((k, v) {
      data[k] = v;
      engine!.touch('note/$k');
    });
    pending.clear();
  }

  @override
  String get prefix => 'note';
  @override
  Future<List<String>> keys() async => data.keys.toList();
  @override
  Future<Uint8List?> read(String key) async =>
      data[key] == null ? null : Uint8List.fromList(utf8.encode(data[key]!));
  /// Joins conflicting edits like the app's notes (else the newer one wins).
  bool joins = false;

  @override
  Uint8List? merge(String key, Uint8List local, Uint8List remote) => !joins
      ? null
      : Uint8List.fromList(utf8.encode('${utf8.decode(local)} + ${utf8.decode(remote)}'));

  @override
  Future<void> write(String key, Uint8List? d) async {
    pending.remove(key); // the app drops its timer too
    if (d == null) {
      data.remove(key);
    } else {
      data[key] = utf8.decode(d);
    }
  }
}

class _Device {
  _Device(this.server, this.engine, this.notes, this.dav);
  final _FakeServer server;
  final SyncEngine engine;
  final _Notes notes;
  final CalDavProvider dav;

  static Future<_Device> create(_FakeServer server, {SyncEngine? engine}) async {
    final dav = CalDavProvider(client: MockClient((r) {
      if (server.down) throw const SocketException('offline');
      return server.handle(r);
    }));
    await dav.save(const CalDavConfig(
        url: 'https://x.org/dav/', username: 'u', password: 'p'));
    // Each device needs a database of its own.
    final dir = Directory.systemTemp.createTempSync('sync_test');
    addTearDown(() => deleteTempDir(dir));
    final store = await PlannerStore.open(path: '${dir.path}/planner.db');
    final notes = _Notes();
    engine ??= SyncEngine();
    notes.engine = engine;
    await engine.attach(store, [notes]);
    await engine.setEnabled(true);
    engine.backend = CalDavSyncBackend(dav);
    return _Device(server, engine, notes, dav);
  }

  /// Edits a note the way the app does.
  Future<void> edit(String key, String? text) async {
    if (text == null) {
      notes.data.remove(key);
    } else {
      notes.data[key] = text;
    }
    engine.touch('note/$key');
    // Edits on different devices must not share a millisecond.
    await Future<void>.delayed(const Duration(milliseconds: 3));
  }

  Future<void> sync() async {
    await engine.syncNow();
    expect(engine.error, isNull);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('items survive the trip through iCalendar', () {
    final bytes = Uint8List.fromList(List.generate(300000, (i) => i * 7 % 256));
    final ics = CalDavSyncBackend.buildItem(
        RemoteItem(id: 'photo/ab12', updatedAt: 1763800000123, data: bytes));
    expect(ics.split('\r\n').every((l) => l.length <= 75), isTrue);
    final back = CalDavSyncBackend.parseItem(ics)!;
    expect(back.id, 'photo/ab12');
    expect(back.updatedAt, 1763800000123);
    expect(back.deleted, isFalse);
    expect(back.data, bytes);

    final gone = CalDavSyncBackend.parseItem(CalDavSyncBackend.buildItem(
        RemoteItem(id: 'ink/2026-11-21', updatedAt: 5, deleted: true, data: Uint8List(0))))!;
    expect(gone.deleted, isTrue);
    expect(gone.data, isEmpty);

    final file = CalDavSyncBackend.fileOf('ink/2026-11-21');
    expect(file, 'ink__2026-11-21.ics');
    expect(CalDavSyncBackend.idOfFile(file), 'ink/2026-11-21');
  });

  test('two devices converge, newest edit wins, deletes travel', () async {
    final server = _FakeServer();
    final a = await _Device.create(server), b = await _Device.create(server);

    // Existing local data is uploaded on the first sync.
    a.notes.data['2026-01-05'] = 'old note';
    await a.sync();
    await b.sync();
    expect(b.notes.data['2026-01-05'], 'old note');

    await a.edit('2026-01-06', 'from a');
    await a.sync();
    await b.sync();
    expect(b.notes.data['2026-01-06'], 'from a');

    // Both change the same note; the later edit wins on both.
    await a.edit('2026-01-06', 'a again');
    await b.edit('2026-01-06', 'b last');
    await a.sync();
    await b.sync();
    await a.sync();
    expect(a.notes.data['2026-01-06'], 'b last');
    expect(b.notes.data['2026-01-06'], 'b last');

    // Deleting on one device removes it on the other.
    await b.edit('2026-01-05', null);
    await b.sync();
    await a.sync();
    expect(a.notes.data.containsKey('2026-01-05'), isFalse);
    a.engine.dispose();
    b.engine.dispose();
  });

  test('a concurrent edit is detected by the server version and both texts are kept', () async {
    final server = _FakeServer();
    final a = await _Device.create(server), b = await _Device.create(server);
    a.notes.joins = b.notes.joins = true;
    await a.edit('k', 'base');
    await a.sync();
    await b.sync();
    // b's clock is far behind, so by time its edit would lose silently.
    await a.edit('k', 'from a');
    await b.edit('k', 'from b');
    await a.sync();
    await b.sync(); // the server has a's edit: kept next to b's
    await a.sync();
    expect(b.notes.data['k'], 'from b + from a');
    expect(a.notes.data['k'], b.notes.data['k']);
    a.engine.dispose();
    b.engine.dispose();
  });

  test('a write that lost the race to another device is refused by the server', () async {
    final server = _FakeServer();
    final a = await _Device.create(server), b = await _Device.create(server);
    await a.edit('k', 'base');
    await a.sync();
    await b.sync();
    await a.edit('k', 'a');
    await a.sync();
    final before = server.files.values.single;
    // b thinks the server still has "base": its PUT must not overwrite.
    await b.edit('k', 'b');
    final backend = CalDavSyncBackend(b.dav);
    await backend.prepare();
    await expectLater(
        backend.write(
            RemoteItem(id: 'note/k', updatedAt: 1, data: Uint8List.fromList([1])),
            expected: '"1"'),
        throwsA(isA<SyncConflict>()));
    expect(server.files.values.single, before);
    a.engine.dispose();
    b.engine.dispose();
  });

  test('typing not yet saved is not overwritten by the server', () async {
    final server = _FakeServer();
    final a = await _Device.create(server), b = await _Device.create(server);
    await a.edit('k', 'from a');
    await a.sync();
    // b is typing in the same note; the debounce has not fired yet.
    await Future<void>.delayed(const Duration(milliseconds: 3));
    b.notes.pending['k'] = 'b typing';
    await b.sync();
    expect(b.notes.data['k'], 'b typing');
    await a.sync();
    expect(a.notes.data['k'], 'b typing');
    a.engine.dispose();
    b.engine.dispose();
  });

  test('after failing offline it tries again by itself', () async {
    final server = _FakeServer()..down = true;
    final a = await _Device.create(server,
        engine: SyncEngine(retryFirst: const Duration(milliseconds: 50)));
    await a.edit('k', 'written offline');
    await a.engine.syncNow();
    expect(a.engine.error, isNotNull);
    server.down = false;
    // No edit, no resume: only the retry can bring it across.
    // The file lands before the retry has finished, so wait for it to end too.
    for (var i = 0;
        i < 50 && (server.files.isEmpty || a.engine.running);
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(server.files, hasLength(1));
    expect(a.engine.error, isNull);
    a.engine.dispose();
  });

  test('a settled sync transfers nothing, even without PUT etags', () async {
    final server = _FakeServer()..sendPutEtag = false;
    final a = await _Device.create(server);
    await a.edit('k', 'v');
    await a.sync();
    final puts = server.puts;
    server.gets = 0;
    await a.sync();
    expect(server.gets, 0);
    expect(server.puts, puts);
    a.engine.dispose();
  });

  test('a file removed from the server is uploaded again', () async {
    final server = _FakeServer();
    final a = await _Device.create(server);
    await a.edit('k', 'v');
    await a.sync();
    server.files.clear();
    server.etags.clear();
    await a.sync();
    expect(server.files, hasLength(1));
    a.engine.dispose();
  });

  test('the notebook calendar is not offered as an event calendar', () async {
    final server = _FakeServer();
    final a = await _Device.create(server);
    await a.edit('k', 'v');
    await a.sync();
    expect(server.created, isTrue);
    final cals = await a.dav.test(const CalDavConfig(
        url: 'https://x.org/dav/', username: 'u', password: 'p'));
    expect(cals.map((c) => c.name), ['Work']);
    a.engine.dispose();
  });

  test('the account is told by server and user, not by password or spelling', () async {
    final dav = CalDavProvider(client: MockClient((_) async => http.Response('', 404)));
    final backend = CalDavSyncBackend(dav);
    expect(backend.account, isNull);
    Future<String?> of(String url, String user, String password) async {
      await dav.save(CalDavConfig(url: url, username: user, password: password));
      return backend.account;
    }

    final first = await of('https://x.org/dav/', 'ann', 'p');
    expect(await of('https://X.org/dav', 'Ann', 'new'), first);
    expect(await of('https://y.org/dav/', 'ann', 'p'), isNot(first));
    expect(await of('https://x.org/dav/', 'bob', 'p'), isNot(first));
  });
}
