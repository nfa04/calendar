import 'dart:convert';
import 'dart:typed_data';

import '../calendar/google_calendar_provider.dart';
import '../calendar/models.dart';
import 'sync_backend.dart';
import '../l10n.dart';

/// Keeps the notebook in the user's Google account, in a calendar called
/// "Notebook data". Google events cannot carry files, so every item is stored
/// as base64 in the events' private extended properties, split over as many
/// events as needed ("chunks"). The events sit on a far-away date and the
/// calendar is hidden from the app's own calendar list.
class GoogleSyncBackend implements SyncBackend {
  GoogleSyncBackend(this._google, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final GoogleCalendarProvider _google;
  final DateTime Function() _clock;

  /// An upload that got no new chunk for this long was given up. (One chunk
  /// takes a minute at the very most.)
  static const abandonedAfter = Duration(minutes: 10);
  String? _calendar;

  /// The [account] that [_calendar] was found in.
  String? _calendarOf;

  /// Chunks last seen per item, to remove leftovers when an item shrinks.
  final _counts = <String, int>{};

  /// Characters of base64 per property (Google allows 1024 for key + value),
  /// and properties per event. All of an event's extended properties together
  /// may not exceed about 32 KB, so an event holds well under that.
  static const _perProp = 1000, _propsPerEvent = 24;
  static const _chunkChars = _perProp * _propsPerEvent;

  @override
  String get label => 'Google Calendar';

  @override
  bool get ready => _google.signedIn;
  @override
  bool get signedOut => _google.needsSignIn;

  @override
  String? get account {
    final email = _google.email;
    return email == null ? null : 'google|${email.toLowerCase()}';
  }

  @override
  Future<void> prepare() => _guard(() async {
        // Signing in again may have been with another Google account.
        if (_calendar != null && _calendarOf == account) return;
        _calendar = null;
        _calendarOf = account;
        final found = <String>[];
        String? page;
        do {
          final r = await _google.api('GET', '/users/me/calendarList',
              query: {'minAccessRole': 'owner', 'pageToken': ?page});
          _check(r.status, r.error, 'find the notebook calendar');
          for (final c in (r.json['items'] as List? ?? const [])) {
            final m = c as Map<String, dynamic>;
            if (m['summary'] == GoogleCalendarProvider.dataCalendarName &&
                m['deleted'] != true) {
              found.add(m['id'] as String);
            }
          }
          page = r.json['nextPageToken'] as String?;
        } while (page != null);
        if (found.isNotEmpty) {
          found.sort();
          _calendar = found.first;
          return;
        }
        final r = await _google.api('POST', '/calendars',
            body: {'summary': GoogleCalendarProvider.dataCalendarName});
        _check(r.status, r.error, 'create the notebook calendar');
        _calendar = r.json['id'] as String;
      });

  @override
  Future<Map<String, String>> list() => _guard(() async {
        final tags = <String, List<String>>{};
        final counts = <String, int>{};
        String? page;
        do {
          final r = await _google.api('GET', _events, query: {
            'maxResults': '2500',
            'fields': 'nextPageToken,items(id,etag,extendedProperties/private(nb_id,nb_total))',
            'pageToken': ?page,
          });
          _check(r.status, r.error, 'list the notebook');
          for (final e in (r.json['items'] as List? ?? const [])) {
            final m = e as Map<String, dynamic>;
            final props = (m['extendedProperties']?['private'] as Map?) ?? const {};
            final id = props['nb_id'] as String?;
            if (id == null) continue;
            (tags[id] ??= []).add('${m['id']}=${m['etag']}');
            // (The most of any chunk: an interrupted upload leaves two kinds.)
            final total = int.tryParse('${props['nb_total']}') ?? 1;
            if (total > (counts[id] ?? 0)) counts[id] = total;
          }
          page = r.json['nextPageToken'] as String?;
        } while (page != null);
        _counts
          ..clear()
          ..addAll(counts);
        return {
          for (final e in tags.entries) e.key: (e.value..sort()).join(',')
        };
      });

  @override
  Future<RemoteItem?> read(String id) => _guard(() async {
        final chunks = <int, Map>{};
        DateTime? touched; // when Google last got a chunk
        String? page;
        do {
          final r = await _google.api('GET', _events, query: {
            'privateExtendedProperty': 'nb_id=$id',
            'maxResults': '2500',
            'pageToken': ?page,
          });
          _check(r.status, r.error, tr('read {id}', {'id': id}));
          for (final e in (r.json['items'] as List? ?? const [])) {
            final props = ((e as Map)['extendedProperties']?['private'] as Map?) ?? const {};
            final n = int.tryParse('${props['nb_chunk']}');
            if (n != null) chunks[n] = props;
            final at = DateTime.tryParse('${e['updated']}');
            if (at != null && (touched == null || at.isAfter(touched))) touched = at;
          }
          page = r.json['nextPageToken'] as String?;
        } while (page != null);
        if (chunks.isEmpty) return null;
        final first = chunks[0];
        final total = int.tryParse('${first?['nb_total']}') ?? chunks.length;
        // Every chunk must come from the same upload. One cut off halfway
        // leaves new chunks next to old ones, and stitching those together
        // would give a broken photo that is never repaired (the finished
        // upload carries the same time, so it would not count as newer).
        final version = first?['nb_updated'];
        final complete = first != null &&
            Iterable<int>.generate(total).every((c) =>
                chunks[c] != null &&
                chunks[c]!['nb_updated'] == version &&
                '${chunks[c]!['nb_total']}' == '$total');
        if (!complete) {
          throw SyncIncomplete(
              tr('{id} is only partly uploaded; it will be picked up later.', {'id': id}),
              abandoned: touched != null &&
                  _clock().difference(touched) > abandonedAfter);
        }
        _counts[id] = total;
        final b64 = StringBuffer();
        for (var c = 0; c < total; c++) {
          final props = chunks[c]!;
          for (var k = 0; k < 300; k++) {
            final v = props['d$k'];
            if (v == null) break;
            b64.write(v);
          }
        }
        return RemoteItem(
          id: id,
          updatedAt: int.tryParse('${first['nb_updated']}') ?? 0,
          deleted: first['nb_deleted'] == '1',
          data: Uint8List.fromList(base64.decode(b64.toString())),
        );
      });

  @override
  Future<String?> write(RemoteItem item, {String? expected}) => _guard(() async {
        final b64 = item.deleted ? '' : base64.encode(item.data);
        final total = b64.isEmpty ? 1 : (b64.length / _chunkChars).ceil();
        final tags = <String>[];
        // A device put to sleep between two chunks may wake up much later.
        // Another one may have repaired the item by then ([SyncIncomplete]):
        // the rest must not go on top of that. Look again and start over.
        var last = _clock();
        void stillOurs() {
          final now = _clock();
          if (now.difference(last) > abandonedAfter ~/ 2) throw const SyncConflict();
          last = now;
        }

        for (var c = 0; c < total; c++) {
          stillOurs();
          final part = b64.isEmpty
              ? ''
              : b64.substring(
                  c * _chunkChars,
                  (c + 1) * _chunkChars > b64.length ? b64.length : (c + 1) * _chunkChars);
          final props = <String, String>{
            'nb_id': item.id,
            'nb_updated': '${item.updatedAt}',
            'nb_chunk': '$c',
            'nb_total': '$total',
            if (item.deleted) 'nb_deleted': '1',
          };
          for (var k = 0; k * _perProp < part.length; k++) {
            final end = (k + 1) * _perProp > part.length ? part.length : (k + 1) * _perProp;
            props['d$k'] = part.substring(k * _perProp, end);
          }
          final eid = eventId(item.id, c);
          final body = <String, Object?>{
            'id': eid,
            'status': 'confirmed',
            'summary': item.id,
            'start': {'date': '2000-01-01'},
            'end': {'date': '2000-01-02'},
            'transparency': 'transparent',
            'reminders': {'useDefault': false},
            'extendedProperties': {'private': props},
          };
          var r = await _google.api('POST', _events, body: body);
          if (r.status == 409) {
            r = await _google.api('PUT', '$_events/$eid', body: body);
          }
          _check(r.status, r.error, tr('save {id}', {'id': item.id}));
          tags.add('$eid=${r.json['etag']}');
        }
        if (total > 1) stillOurs();
        final old = _counts[item.id] ?? total;
        for (var c = total; c < old; c++) {
          await _google.api('DELETE', '$_events/${eventId(item.id, c)}');
        }
        _counts[item.id] = total;
        return (tags..sort()).join(',');
      });

  String get _events => '/calendars/${Uri.encodeComponent(_calendar!)}/events';

  /// Google event ids are 5–1024 characters of `a-v` and `0-9`; hex is a
  /// subset of that.
  static String eventId(String id, int chunk) {
    final hex = utf8
        .encode('$id#$chunk')
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'nb$hex';
  }

  void _check(int status, String error, String what) {
    if (status >= 200 && status < 300) return;
    if (status == 401 || status == 403) {
      throw SyncException(tr('Google would not let the app {what} ({code}).', {'what': tr(what), 'code': status}), fatal: true);
    }
    throw SyncException(tr('Could not {what}: {error}', {'what': tr(what), 'error': error}));
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on SyncException {
      rethrow;
    } on CalendarException catch (e) {
      throw SyncException(e.message, fatal: true);
    }
  }
}

/// Uses the first backend that has an account: CalDAV wins over Google if
/// both are set up, and the first account of a kind over later ones.
class AutoSyncBackend implements SyncBackend {
  AutoSyncBackend(List<SyncBackend> backends) : _source = (() => backends);

  /// For a list that changes as accounts come and go (must never be empty).
  AutoSyncBackend.of(List<SyncBackend> Function() source) : _source = source;

  final List<SyncBackend> Function() _source;
  List<SyncBackend> get backends => _source();

  /// The first account that is set up, or that was and must sign in again
  /// (it keeps the notebook meanwhile).
  SyncBackend get _active =>
      backends.firstWhere((b) => b.ready || b.signedOut, orElse: () => backends.first);

  @override
  String get label => _active.label;
  @override
  bool get ready => _active.ready;
  @override
  bool get signedOut => _active.signedOut;
  @override
  String? get account => _active.account;
  @override
  Future<void> prepare() => _active.prepare();
  @override
  Future<Map<String, String>> list() => _active.list();
  @override
  Future<RemoteItem?> read(String id) => _active.read(id);
  @override
  Future<String?> write(RemoteItem item, {String? expected}) =>
      _active.write(item, expected: expected);
}
