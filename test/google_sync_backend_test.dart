import 'dart:convert';
import 'dart:typed_data';

import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/sync/google_sync_backend.dart';
import 'package:calendar_masha/sync/sync_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A tiny stand-in for the Calendar API: one data calendar and its events.
class FakeGoogle {
  final events = <String, Map<String, dynamic>>{};
  var calendars = <Map<String, dynamic>>[];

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
      return ok(events[body['id']] = {...body, 'etag': '"1"'});
    }
    if (r.method == 'PUT') {
      return ok(events[id!] = {...body, 'etag': '"2"'});
    }
    if (r.method == 'DELETE') {
      return events.remove(id) == null ? http.Response('{}', 404) : ok({});
    }
    return http.Response('{}', 400);
  }
}

Future<GoogleSyncBackend> signedIn(FakeGoogle fake) async {
  SharedPreferences.setMockInitialValues({'google_refresh': 'rt', 'google_email': 'a@b.c'});
  final g = GoogleCalendarProvider(
      clientId: 'x', clientSecret: 'y', client: MockClient(fake.handle));
  await g.load();
  return GoogleSyncBackend(g);
}

void main() {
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
