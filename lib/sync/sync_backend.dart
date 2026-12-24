import 'dart:typed_data';
import '../l10n.dart';

/// One synchronised piece of the notebook: a day's handwriting, a note, a
/// photo and so on. [id] looks like `ink/2026-11-21`.
class RemoteItem {
  const RemoteItem({
    required this.id,
    required this.updatedAt,
    this.deleted = false,
    required this.data,
  });

  final String id;

  /// When it was last edited, in milliseconds since the epoch. The newer
  /// edit wins when two devices disagree.
  final int updatedAt;

  /// A tombstone: the item was removed, [data] is empty.
  final bool deleted;
  final Uint8List data;
}

class SyncException implements Exception {
  const SyncException(this._message, {this.fatal = false});
  final String _message;

  /// Shown to people, so in their language.
  String get message => tr(_message);

  /// The whole sync should stop (wrong password, server unreachable), as
  /// opposed to a problem with just one item.
  final bool fatal;
  @override
  String toString() => message;
}

/// The item is only partly on the server: a device is uploading it, or
/// stopped halfway.
class SyncIncomplete extends SyncException {
  const SyncIncomplete(super.message, {required this.abandoned});

  /// Nothing has been added for so long that nobody is uploading any more.
  /// What was there before is already partly overwritten, so a device that
  /// still has the item should upload its copy.
  final bool abandoned;
}

/// The server's copy changed since we last saw it, so a write that expected
/// the old version was refused. The engine reads the new copy and merges.
class SyncConflict implements Exception {
  const SyncConflict();
  @override
  String toString() => 'SyncConflict';
}

/// Where the notebook is kept remotely. The sync engine only knows this
/// interface, so a new kind of storage (WebDAV files on a Nextcloud, say) is
/// one more implementation and nothing else changes.
abstract class SyncBackend {
  /// Short name for the settings screen, e.g. "CalDAV".
  String get label;

  /// Whether the backend has an account to talk to.
  bool get ready;

  /// The account is known but must sign in again. It still holds the
  /// notebook: sync waits for the sign-in instead of moving to another account.
  bool get signedOut => false;

  /// Which account this is, the same on every start; another server, user or
  /// kind of account gives another one. Null: not known (yet).
  String? get account => null;

  /// Creates whatever is needed on the server (a folder, a calendar…).
  Future<void> prepare();

  /// Every item on the server with an opaque version tag that changes
  /// whenever the item does (an ETag, typically).
  Future<Map<String, String>> list();

  /// The item, or null if it is gone.
  Future<RemoteItem?> read(String id);

  /// Stores [item], replacing what is there. Returns the new version tag if
  /// the server told us. [expected] is the version tag we last saw (null: we
  /// believe the item is not there); a backend that can, throws [SyncConflict]
  /// instead of overwriting a copy that has a different one.
  Future<String?> write(RemoteItem item, {String? expected});
}
