import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/sync/google_sync_backend.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:calendar_masha/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_dir.dart';

/// A tiny stand-in for the Calendar API: one data calendar and its events.
class FakeGoogle {
  final events = <String, Map<String, dynamic>>{};
  var calendars = <Map<String, dynamic>>[];

  /// Google's clock, and how many more writes get through.
  DateTime now = DateTime.utc(2026, 1, 1);
  int? writesLeft;

  /// Runs after each write.
  Future<void> Function()? wrote;

  var _n = 0;

  Future<http.Response> handle(http.Request r) async {
    Map<String, dynamic> j(Object o) => {};
    final path = r.url.path;
    http.Response ok(Object o) => http.Response(jsonEncode(o), 200);
    if (r.url.host == 'oauth2.googleapis.com') {
      return ok({'access_token': 'at', 'expires_in': 3600});
    }
    if (path.endsWith('/calendarList')) return ok({'items': calendars});
    if (path.endsWith('/calendars') && r.method == 'POST') {
      final c = {'id': 'data@group', 'summary': jsonDecode(r.body)['summary']};
      calendars.add(c);
      return ok(c);
    }
    final m = RegExp(r'/events(?:/(.+))?$').firstMatch(path);
    final left = writesLeft;
    if (r.method != 'GET' && left != null) {
      if (left == 0) throw http.ClientException('connection lost');
      writesLeft = left - 1;
    }
    Map<String, dynamic> stored(Map<String, dynamic> body) => events['${body['id']}'] = {
          ...body,
          'etag': '"${++_n}"',
          'updated': now.toIso8601String(),
        };
    if (m == null) return http.Response('{}', 404);
    final id = m.group(1);
    if (r.method == 'GET') {
      final filter = r.url.queryParameters['privateExtendedProperty'];
      final items = events.values.where((e) {
        if (filter == null) return true;
        final kv = filter.split('=');
        return e['extendedProperties']['private'][kv[0]] == kv.sublist(1).join('=');
      }).toList();
      return ok({'items': items});
    }
    final body = r.body.isEmpty ? j(0) : jsonDecode(r.body) as Map<String, dynamic>;
    if (r.method == 'POST') {
      if (events.containsKey(body['id'])) return http.Response('{}', 409);
      final e = stored(body);
      await wrote?.call();
      return ok(e);
    }
    if (r.method == 'PUT') {
      final e = stored(body);
      await wrote?.call();
      return ok(e);
    }
    if (r.method == 'DELETE') {
      return events.remove(id) == null ? http.Response('{}', 404) : ok({});
    }
    return http.Response('{}', 400);
  }
}

Future<GoogleSyncBackend> signedIn(FakeGoogle fake, {DateTime Function()? clock}) async {
  SharedPreferences.setMockInitialValues({'google_refresh': 'rt', 'google_email': 'a@b.c'});
  final g = GoogleCalendarProvider(
      clientId: 'x', clientSecret: 'y', client: MockClient(fake.handle));
  await g.load();
  return GoogleSyncBackend(g, clock: clock ?? () => fake.now);
}

class _Photos extends SyncAdapter {
  final data = <String, Uint8List>{};
  @override
  String get prefix => 'photo';
  @override
  Future<List<String>> keys() async => data.keys.toList();
  @override
  Future<Uint8List?> read(String key) async => data[key];
  @override
  Future<void> write(String key, Uint8List? d) async =>
      d == null ? data.remove(key) : data[key] = d;
}

/// One device with a notebook of its own.
class _Device {
  _Device(this.engine, this.photos);
  final SyncEngine engine;
  final _Photos photos;

  static Future<_Device> open(FakeGoogle fake) async {
    final backend = await signedIn(fake);
    final dir = Directory.systemTemp.createTempSync('google_sync');
    addTearDown(() => deleteTempDir(dir));
    final photos = _Photos();
    final engine = SyncEngine(
        debounce: const Duration(days: 1),
        retryFirst: const Duration(days: 1),
        clock: () => fake.now.millisecondsSinceEpoch);
    addTearDown(engine.dispose);
    await engine.attach(await PlannerStore.open(path: '${dir.path}/p.db'), [photos]);
    await engine.setEnabled(true);
    engine.backend = backend;
    return _Device(engine, photos);
  }

  void put(String key, Uint8List? d) {
    d == null ? photos.data.remove(key) : photos.data[key] = d;
    engine.touch('photo/$key');
  }
}

void main() {
  group('an upload that stops halfway', () {
    Uint8List big(int seed) =>
        Uint8List.fromList(List.generate(100000, (i) => (i * seed) % 251));
    final before = big(1), after = big(3);
    late FakeGoogle fake;
    late _Device a, b;

    setUp(() async {
      ProblemCenter.instance.reset();
      fake = FakeGoogle();
      a = await _Device.open(fake);
      b = await _Device.open(fake);
      a.put('p', before);
      await a.engine.syncNow();
      await b.engine.syncNow();
      expect(b.photos.data['p'], before);
      // A changes it, but only two chunks get through.
      fake.now = fake.now.add(const Duration(hours: 1));
      a.put('p', after);
      fake.writesLeft = 2;
      await a.engine.syncNow();
      expect(a.engine.error, isNotNull);
      fake.writesLeft = null;
      ProblemCenter.instance.reset();
    });

    test('is left alone, and no error, while it may still be going on', () async {
      final n = fake._n;
      await b.engine.syncNow();
      expect(b.engine.error, isNull);
      expect(ProblemCenter.instance.active, isEmpty);
      expect(fake._n, n);
      expect(b.photos.data['p'], before);
    });

    test('is repaired by another device, and a new one can read it', () async {
      fake.now = fake.now.add(const Duration(minutes: 11));
      // A new device has nothing to repair it with, and nothing to report.
      final c = await _Device.open(fake);
      await c.engine.syncNow();
      expect(c.engine.error, isNull);
      expect(c.photos.data, isEmpty);

      await b.engine.syncNow();
      expect(b.engine.error, isNull);
      await c.engine.syncNow();
      expect(c.photos.data['p'], before);
      expect(ProblemCenter.instance.active, isEmpty);

      // The first device comes back after all: its change is not lost.
      await a.engine.syncNow();
      expect(a.engine.error, isNull);
      await b.engine.syncNow();
      await c.engine.syncNow();
      for (final d in [a, b, c]) {
        expect(d.photos.data['p'], after);
      }
    });

    test('a deletion made here goes up in its place', () async {
      final c = await _Device.open(fake);
      b.put('p', null);
      fake.now = fake.now.add(const Duration(minutes: 11));
      await b.engine.syncNow();
      expect(b.engine.error, isNull);
      await c.engine.syncNow();
      expect(c.engine.error, isNull);
      expect(c.photos.data, isEmpty);
      expect(fake.events, hasLength(1), reason: 'no chunks left over');
    });

    test('and goes on much later never mixes with the repair', () async {
      // A tries again and falls asleep after its second chunk. B repairs the
      // item meanwhile.
      var writes = 0;
      fake.wrote = () async {
        if (++writes != 2) return;
        fake.wrote = null;
        fake.now = fake.now.add(const Duration(minutes: 11));
        await b.engine.syncNow();
        expect(b.engine.error, isNull);
      };
      await a.engine.syncNow();
      expect(fake.wrote, isNull);
      expect(a.engine.error, isNull, reason: 'it looked again and started over');
      await b.engine.syncNow();
      expect(b.engine.error, isNull);
      expect(a.photos.data['p'], after);
      expect(b.photos.data['p'], after);
    });
  });

  test('an item round-trips through chunked events, and shrinking removes chunks', () async {
    final fake = FakeGoogle();
    final b = await signedIn(fake);
    expect(b.ready, true);
    await b.prepare();
    expect(fake.calendars.single['summary'], 'Notebook data');

    final big = Uint8List.fromList(List.generate(100000, (i) => i % 251));
    await b.write(RemoteItem(id: 'photo/a b', updatedAt: 5, data: big));
    expect(fake.events.length, greaterThan(1));
    expect(fake.events.keys.every((k) => RegExp(r'^[a-v0-9]{5,}$').hasMatch(k)), true);

    expect((await b.list()).keys, ['photo/a b']);
    final back = (await b.read('photo/a b'))!;
    expect(back.updatedAt, 5);
    expect(back.data, big);

    // Rewriting (409 -> PUT) with something small leaves a single event.
    await b.write(RemoteItem(id: 'photo/a b', updatedAt: 6, data: Uint8List.fromList([1, 2, 3])));
    expect(fake.events.length, 1);
    expect((await b.read('photo/a b'))!.data, [1, 2, 3]);

    await b.write(RemoteItem(id: 'photo/a b', updatedAt: 7, deleted: true, data: Uint8List(0)));
    final gone = (await b.read('photo/a b'))!;
    expect(gone.deleted, true);
    expect(await b.read('nothing/here'), isNull);
  });

  test('chunks from two different uploads are never stitched together', () async {
    final fake = FakeGoogle();
    final b = await signedIn(fake);
    await b.prepare();
    final big = Uint8List.fromList(List.generate(100000, (i) => i % 251));
    await b.write(RemoteItem(id: 'photo/p', updatedAt: 5, data: big));
    expect(fake.events.length, greaterThan(1));
    // A newer upload got its first chunk in, then the connection dropped.
    final first = fake.events[GoogleSyncBackend.eventId('photo/p', 0)]!;
    first['extendedProperties']['private']['nb_updated'] = '6';
    await expectLater(b.read('photo/p'), throwsA(isA<SyncException>()));
    // Finishing the upload makes it readable again.
    await b.write(RemoteItem(id: 'photo/p', updatedAt: 6, data: big));
    expect((await b.read('photo/p'))!.data, big);
  });

  test('the notebook calendar is not listed as a calendar', () async {
    final fake = FakeGoogle()
      ..calendars = [
        {'id': 'a@b.c', 'summary': 'Me', 'accessRole': 'owner'},
        {'id': 'data@group', 'summary': 'Notebook data', 'accessRole': 'owner'},
      ];
    SharedPreferences.setMockInitialValues({'google_refresh': 'rt', 'google_email': 'a@b.c'});
    final g = GoogleCalendarProvider(
        clientId: 'x', clientSecret: 'y', client: MockClient(fake.handle));
    await g.load();
    expect((await g.listCalendars()).map((c) => c.name), ['Me']);
  });
}
