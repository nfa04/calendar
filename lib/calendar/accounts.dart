import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../sync/caldav_sync_backend.dart';
import '../sync/google_sync_backend.dart';
import '../sync/sync_backend.dart';
import 'caldav_provider.dart';
import 'google_calendar_provider.dart';
import 'offline_calendar.dart';

enum AccountKind { caldav, google }

/// One signed-in (or set-up) calendar account: a CalDAV server login or a
/// Google account. Its [provider] keeps working offline.
class CalendarAccount {
  CalendarAccount.dav(CalDavProvider this.dav)
      : google = null,
        kind = AccountKind.caldav {
    provider = OfflineCalendar(dav!,
        source: dav!.sourceKey,
        idPrefix: dav!.idPrefix,
        account: () => dav!.config == null
            ? null
            : '${dav!.config!.url}|${dav!.config!.username}');
    sync = CalDavSyncBackend(dav!);
  }

  CalendarAccount.google(GoogleCalendarProvider this.google)
      : dav = null,
        kind = AccountKind.google {
    provider = OfflineCalendar(google!,
        source: google!.sourceKey,
        idPrefix: google!.idPrefix,
        // The email survives a refused or expired sign-in; only signing out
        // clears it.
        account: () => google!.email ?? (google!.signedIn ? '?' : null));
    sync = GoogleSyncBackend(google!);
  }

  final AccountKind kind;
  final CalDavProvider? dav;
  final GoogleCalendarProvider? google;
  late final OfflineCalendar provider;

  /// Keeps the notebook, when this is the account that holds it.
  late final SyncBackend sync;

  /// Whether the account is set up (signed in).
  bool get isSet => dav?.configured ?? google!.signedIn;

  /// An account that is known but must sign in again (Google refused its
  /// sign-in, or a CalDAV server the password): it keeps its
  /// saved events and waiting changes until she does (see
  /// [GoogleCalendarProvider.needsSignIn]).
  bool get needsSignIn => dav?.needsSignIn ?? google!.needsSignIn;

  /// Changes when the account is signed out, signed in again or removed.
  Listenable get authChanges => dav?.authChanges ?? google!.authChanges;

  String get idPrefix => dav?.idPrefix ?? google!.idPrefix;

  /// Null for the first account of a kind.
  String? get accountId => dav != null ? dav!.accountId : google!.accountId;

  /// Names the account in saved data and as a backend choice.
  String get key => dav?.sourceKey ?? google!.sourceKey;

  /// Who it is: the CalDAV user name or the Google email.
  String get label => dav != null
      ? (dav!.config?.username ?? 'CalDAV')
      : (google!.email ?? tr('Google account'));

  /// What kind of account it is, with the server for CalDAV.
  String get detail => dav != null ? (dav!.config?.url ?? '') : 'Google Calendar';

  /// "CalDAV · me@example.org", for choosing between accounts.
  String get title => '${kind == AccountKind.caldav ? 'CalDAV' : 'Google'} · $label';

  bool ownsId(String id) => id.startsWith(idPrefix);
}

/// Every calendar account of the app. The first CalDAV and the first Google
/// account always have a slot (so they keep their saved settings and ids);
/// more can be added, and are remembered by id.
class CalendarAccounts extends ChangeNotifier {
  CalendarAccounts({
    CalDavProvider? firstDav,
    GoogleCalendarProvider? firstGoogle,
    this.newDav,
    this.newGoogle,
  }) {
    _adopt(CalendarAccount.dav(firstDav ?? CalDavProvider.instance));
    _adopt(CalendarAccount.google(firstGoogle ?? GoogleCalendarProvider.instance));
  }

  static final CalendarAccounts instance = CalendarAccounts();

  /// Make the providers of added accounts; replaceable in tests.
  final CalDavProvider Function(String id)? newDav;
  final GoogleCalendarProvider Function(String id)? newGoogle;

  static const _extrasKey = 'extra_accounts';
  final _all = <CalendarAccount>[];

  /// Takes [a] in, passing on when its sign-in changes: whoever listens
  /// to the accounts (the notice) hears of a refusal found anywhere, at once.
  void _adopt(CalendarAccount a) {
    _all.add(a);
    a.authChanges.addListener(notifyListeners);
  }

  /// All slots, set up or not: CalDAV accounts first, then Google.
  List<CalendarAccount> get slots => [
        ..._all.where((a) => a.kind == AccountKind.caldav),
        ..._all.where((a) => a.kind == AccountKind.google),
      ];

  /// The accounts that are set up.
  List<CalendarAccount> get set => [for (final a in slots) if (a.isSet) a];

  /// The account whose id is [id] (a calendar or event id), if there is one.
  CalendarAccount? owner(String id) {
    for (final a in _all) {
      if (a.ownsId(id)) return a;
    }
    return null;
  }

  /// The account that holds the notebook: the first one that is set up,
  /// CalDAV before Google. One that must sign in again keeps it meanwhile
  /// (the notebook does not move to another account behind her back).
  CalendarAccount? get notebook {
    for (final a in slots) {
      if (a.sync.ready || a.needsSignIn) return a;
    }
    return null;
  }

  /// Loads every account's saved settings.
  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    for (final entry in p.getStringList(_extrasKey) ?? const <String>[]) {
      final i = entry.indexOf(':');
      if (i < 0) continue;
      final id = entry.substring(i + 1);
      if (_all.any((a) => a.key.endsWith('-$id'))) continue;
      switch (entry.substring(0, i)) {
        case 'caldav':
          _adopt(CalendarAccount.dav(newDav?.call(id) ?? CalDavProvider(accountId: id)));
        case 'google':
          _adopt(CalendarAccount.google(
              newGoogle?.call(id) ?? GoogleCalendarProvider(accountId: id)));
      }
    }
    for (final a in _all) {
      await (a.dav?.load() ?? a.google!.load());
    }
    notifyListeners();
  }

  /// A place for a new account of [kind]: the first slot if it is empty,
  /// else a new one. It only becomes part of the app once [keep] is called
  /// after it was set up, so cancelling leaves nothing behind.
  CalendarAccount blank(AccountKind kind) {
    for (final a in _all) {
      // (An account that must sign in again keeps its slot: a new account
      // would take over its saved events and waiting changes.)
      if (a.kind == kind && !a.isSet && !a.needsSignIn) return a;
    }
    final r = Random.secure();
    final id = List.generate(4, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return kind == AccountKind.caldav
        ? CalendarAccount.dav(newDav?.call(id) ?? CalDavProvider(accountId: id))
        : CalendarAccount.google(newGoogle?.call(id) ?? GoogleCalendarProvider(accountId: id));
  }

  /// The Google slot whose account id is [id] (null: the first one), or a
  /// new one with that id, not kept yet. For a browser sign-in finished
  /// after the page loaded again, when the slot made before is gone.
  CalendarAccount googleSlot(String? id) {
    for (final a in _all) {
      if (a.kind == AccountKind.google && a.accountId == id) return a;
    }
    return CalendarAccount.google(
        newGoogle?.call(id!) ?? GoogleCalendarProvider(accountId: id));
  }

  /// Adds a freshly set up [account] (nothing to do for a first slot).
  Future<void> keep(CalendarAccount account) async {
    if (!_all.contains(account)) {
      _adopt(account);
      await _saveExtras();
    }
    notifyListeners();
  }

  /// Signs out of / forgets [account]. A first slot stays, empty.
  Future<void> remove(CalendarAccount account) async {
    if (account.dav != null) {
      await account.dav!.save(null);
    } else {
      await account.google!.signOut();
    }
    if (account.accountId != null) {
      _all.remove(account);
      account.authChanges.removeListener(notifyListeners);
      await _saveExtras();
    }
    notifyListeners();
  }

  /// Whether another set-up account is [account]'s duplicate.
  bool isDuplicate(CalendarAccount account, {String? email, String? url, String? user}) {
    for (final a in [...set, ...slots.where((a) => a.needsSignIn)]) {
      if (identical(a, account) || a.kind != account.kind) continue;
      if (a.dav != null &&
          a.dav!.config!.url == url &&
          a.dav!.config!.username == user) {
        return true;
      }
      if (a.google != null && email != null && a.google!.email == email) return true;
    }
    return false;
  }

  Future<void> _saveExtras() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_extrasKey, [
      for (final a in _all)
        if (a.accountId != null) '${a.kind.name}:${a.accountId}',
    ]);
  }
}
