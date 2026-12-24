import 'dart:convert';
import 'dart:typed_data';

import '../calendar/caldav_provider.dart';
import '../calendar/ical.dart';
import '../calendar/models.dart';
import 'sync_backend.dart';
import '../l10n.dart';

/// Keeps the notebook in the user's own CalDAV account, in a calendar called
/// "Notebook data" that only holds journal entries (VJOURNAL). Every item is
/// one entry whose payload is an inline base64 `ATTACH`, which any CalDAV
/// server stores as it is.
///
/// A WebDAV backend for Nextcloud files would implement [SyncBackend] the same
/// way, and nothing else needs to change.
class CalDavSyncBackend implements SyncBackend {
  CalDavSyncBackend(this._dav);

  final CalDavProvider _dav;
  Uri? _collection;

  @override
  String get label => 'CalDAV';

  @override
  bool get ready => _dav.configured;

  @override
  bool get signedOut => _dav.needsSignIn;

  @override
  String? get account {
    final c = _dav.config;
    if (c == null) return null;
    // Uri writes the host in lower case.
    final url = '${Uri.tryParse(c.url) ?? c.url}'.replaceFirst(RegExp(r'/+$'), '');
    return 'caldav|$url|${c.username.toLowerCase()}';
  }

  @override
  Future<void> prepare() => _guard(() async {
        _collection = await _dav.dataCollection();
      });

  @override
  Future<Map<String, String>> list() => _guard(() async {
        final tags = await _dav.etagsIn(_collection!);
        final out = <String, String>{};
        tags.forEach((uri, etag) {
          final name = uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
          if (name == null || !name.endsWith('.ics')) return;
          out[idOfFile(name)] = etag;
        });
        return out;
      });

  @override
  Future<RemoteItem?> read(String id) => _guard(() async {
        final r = await _dav.raw('GET', _urlOf(id));
        if (r.statusCode == 404) return null;
        if (r.statusCode != 200) {
          throw SyncException('Could not read $id (server said ${r.statusCode}).');
        }
        return parseItem(utf8.decode(r.bodyBytes));
      });

  @override
  Future<String?> write(RemoteItem item, {String? expected}) => _guard(() async {
        final url = _urlOf(item.id);
        final r = await _dav.raw('PUT', url,
            headers: {
              'Content-Type': 'text/calendar; charset=utf-8',
              if (expected != null) 'If-Match': expected else 'If-None-Match': '*',
            },
            body: buildItem(item));
        if (r.statusCode == 412) throw const SyncConflict();
        if (r.statusCode == 413) {
          throw SyncException(
              tr('The server refused {id}: too large for a calendar entry.', {'id': item.id}));
        }
        if (r.statusCode == 401 || r.statusCode == 403) {
          throw SyncException(
              tr('The server will not let this account write to the notebook ({code}).', {'code': r.statusCode}),
              fatal: true);
        }
        if (r.statusCode < 200 || r.statusCode >= 300) {
          throw SyncException(
              tr('Could not save {id} (server said {code}).', {'id': item.id, 'code': r.statusCode}));
        }
        final etag = r.headers['etag'];
        if (etag != null) return etag;
        // Some servers don't send it with the PUT reply; ask for it.
        try {
          return (await _dav.etagsIn(url)).values.firstOrNull;
        } catch (_) {
          return null;
        }
      });

  Uri _urlOf(String id) => _collection!.resolve(fileOf(id));

  /// Network and credential problems stop the whole sync.
  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on SyncException {
      rethrow;
    } on CalendarException catch (e) {
      throw SyncException(e.message, fatal: true);
    }
  }

  // --- Mapping to files and iCalendar ----------------------------------------

  /// `ink/2026-11-21` ⇄ `ink__2026-11-21.ics`.
  static String fileOf(String id) =>
      '${Uri.encodeComponent(id.replaceAll('/', '__'))}.ics';
  static String idOfFile(String file) =>
      Uri.decodeComponent(file.substring(0, file.length - 4)).replaceAll('__', '/');

  static const _prodId = '-//org.nfa04.calendar//notebook//EN';

  static String buildItem(RemoteItem i) {
    final stamp = formatUtc(DateTime.fromMillisecondsSinceEpoch(
        i.updatedAt > 0 ? i.updatedAt : 0,
        isUtc: true));
    final lines = <String>[
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:$_prodId',
      'BEGIN:VJOURNAL',
      'UID:${i.id.replaceAll('/', '-')}@notebook.org.nfa04.calendar',
      'DTSTAMP:$stamp',
      'LAST-MODIFIED:$stamp',
      'SUMMARY:${escapeText(i.id)}',
      'X-NOTEBOOK-ID:${i.id}',
      'X-NOTEBOOK-UPDATED:${i.updatedAt}',
      if (i.deleted) 'X-NOTEBOOK-DELETED:1',
      if (!i.deleted && i.data.isNotEmpty)
        _foldAscii(
            'ATTACH;FMTTYPE=application/octet-stream;ENCODING=BASE64;VALUE=BINARY:'
            '${base64.encode(i.data)}'),
      'END:VJOURNAL',
      'END:VCALENDAR',
    ];
    return '${lines.join('\r\n')}\r\n';
  }

  static RemoteItem? parseItem(String ics) {
    String? id;
    var updated = 0;
    var deleted = false;
    Uint8List data = Uint8List(0);
    for (final line in unfoldLines(ics)) {
      final p = parseLine(line);
      if (p == null) continue;
      switch (p.name) {
        case 'X-NOTEBOOK-ID':
          id = p.value;
        case 'X-NOTEBOOK-UPDATED':
          updated = int.tryParse(p.value) ?? 0;
        case 'X-NOTEBOOK-DELETED':
          deleted = p.value == '1';
        case 'ATTACH':
          data = base64.decode(p.value);
      }
    }
    return id == null
        ? null
        : RemoteItem(id: id, updatedAt: updated, deleted: deleted, data: data);
  }

  /// Folds a pure-ASCII line at 75 characters (RFC 5545), quickly.
  static String _foldAscii(String line) {
    if (line.length <= 75) return line;
    final out = StringBuffer(line.substring(0, 75));
    for (var i = 75; i < line.length; i += 74) {
      out
        ..write('\r\n ')
        ..write(line.substring(i, i + 74 > line.length ? line.length : i + 74));
    }
    return out.toString();
  }
}
