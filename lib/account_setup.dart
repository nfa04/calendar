import 'dart:convert';

import 'package:flutter/material.dart';

import 'calendar/accounts.dart';
import 'calendar/calendar_service.dart';
import 'calendar/caldav_provider.dart';
import 'calendar/google_web_auth.dart';
import 'l10n.dart';
import 'sync/sync_engine.dart';

/// Setting up and removing calendar accounts: the one flow Settings and the
/// first-launch welcome both use.
class AccountSetup {
  AccountSetup._();

  /// The notebook is kept in one account; a different one means a different
  /// copy, so sync starts over when that account changes.
  static Future<void> notebookMayHaveChanged(CalendarAccount? before) async {
    if (identical(before, CalendarService.instance.accounts.notebook)) return;
    await SyncEngine.instance.reset();
    SyncEngine.instance.syncNow();
  }

  /// Asks for a CalDAV login ([existing] to change one) and keeps the
  /// account. Whether one was saved.
  /// With [passwordAgain] the server and user are filled in and only the
  /// password is asked for (the server refused the saved one).
  static Future<bool> addCalDav(BuildContext context,
      [CalendarAccount? existing, bool passwordAgain = false]) async {
    final accounts = CalendarService.instance.accounts;
    final before = accounts.notebook;
    final account = existing ?? accounts.blank(AccountKind.caldav);
    final config = account.dav!.config;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => CalDavDialog(
          account: account,
          initial: passwordAgain && config != null
              ? CalDavConfig(url: config.url, username: config.username, password: '')
              : config),
    );
    if (saved != true) return false;
    await accounts.keep(account);
    await notebookMayHaveChanged(before);
    return true;
  }

  /// In the browser: finishes the Google sign-in this tab left the app for,
  /// if Google has just sent it back. What went wrong, if anything, to show.
  /// Run at start-up, once the accounts and sync are loaded.
  static Future<String?> finishGoogleWeb() async {
    final back = takeWebAuthReturn();
    if (back == null) return null;
    final (pendingJson, answer) = back;
    // Google's own word on how it went, for the browser console.
    final error = Uri.splitQueryString(answer)['error'];
    if (error != null) debugPrint('Google sign-in came back with: $error');
    if (pendingJson == null) {
      debugPrint('Google sign-in came back, but this tab lost what it left for');
      return tr('Google sign-in could not be finished. Please try again.');
    }
    final accounts = CalendarService.instance.accounts;
    final before = accounts.notebook;
    try {
      final pending = jsonDecode(pendingJson) as Map<String, dynamic>;
      final account = accounts.googleSlot(pending['account'] as String?);
      final google = account.google!;
      if (!await google.finishWebSignIn(answer, pending['state'] as String)) {
        // Declined, or backed out of Google's warning about the app.
        return tr('Google sign-in was cancelled.');
      }
      if (pending['adding'] == true) {
        if (accounts.isDuplicate(account, email: google.email)) {
          await google.signOut();
          return tr('This account is already added.');
        }
        await accounts.keep(account);
        await notebookMayHaveChanged(before);
      }
    } on CalendarException catch (e) {
      return e.message;
    } catch (e) {
      return tr('Google sign-in failed: {error}', {'error': '$e'});
    }
    return null;
  }

  /// Signs in to Google in the browser and keeps the account. Null when it
  /// worked or was cancelled, else what went wrong. [started] gets the
  /// account being signed in, so another tap can cancel it.
  static Future<String?> addGoogle(void Function(CalendarAccount) started) async {
    final accounts = CalendarService.instance.accounts;
    final before = accounts.notebook;
    final blank = accounts.blank(AccountKind.google);
    started(blank);
    try {
      if (await blank.google!.signIn()) {
        if (accounts.isDuplicate(blank, email: blank.google!.email)) {
          await blank.google!.signOut();
          return tr('This account is already added.');
        }
        await accounts.keep(blank);
        await notebookMayHaveChanged(before);
      }
    } on CalendarException catch (e) {
      return e.message;
    } catch (e) {
      return 'Google sign-in failed: $e';
    }
    return null;
  }

  /// Signs in again to a Google account that was signed out (Google
  /// refused its sign-in, or the browser's hour ran out). Null when it worked
  /// or was cancelled, else what went wrong. On the web this leaves the app.
  /// The saved events and waiting changes stay and are sent after this.
  /// A CalDAV account opens its setup with the server and user filled in,
  /// asking for the password only ([context] is needed for that).
  static Future<String?> signInAgain(CalendarAccount account, BuildContext context) async {
    try {
      if (account.dav != null) {
        await addCalDav(context, account, true);
        return null;
      }
      await account.google!.signIn();
    } on CalendarException catch (e) {
      return e.message;
    } catch (e) {
      return tr('Google sign-in failed: {error}', {'error': '$e'});
    }
    return null;
  }

  /// Signs out of / forgets [account].
  static Future<void> remove(CalendarAccount account) async {
    final accounts = CalendarService.instance.accounts;
    final wasNotebook = identical(account, accounts.notebook);
    await accounts.remove(account);
    if (wasNotebook) {
      if (account.dav != null) await SyncEngine.instance.setEnabled(false);
      await SyncEngine.instance.reset();
      SyncEngine.instance.syncNow();
    }
  }
}

/// A known CalDAV provider, so people don't have to look up server addresses.
class CalDavPreset {
  const CalDavPreset(
    this.name, {
    this.url,
    this.hostLabel,
    this.hostHint,
    this.path = '',
    this.userLabel = 'Email address',
    this.help,
  });

  final String name;

  /// Fixed server address; null when the user supplies a host or full URL.
  final String? url;

  /// When set, the user types just a host and [path] is appended.
  final String? hostLabel, hostHint;
  final String path;
  final String userLabel;
  final String? help;

  bool get asksHost => hostLabel != null;
  bool get custom => url == null && !asksHost;
}

const calDavPresets = <CalDavPreset>[
  CalDavPreset('iCloud',
      url: 'https://caldav.icloud.com',
      userLabel: 'Apple ID',
      help: 'Use an app-specific password, not your Apple ID password: '
          'appleid.apple.com → Sign-In and Security → App-Specific Passwords.'),
  CalDavPreset('Fastmail',
      url: 'https://caldav.fastmail.com/dav/',
      help: 'Create an app password for CalDAV in Fastmail\'s '
          'Privacy & Security settings.'),
  CalDavPreset('Nextcloud',
      hostLabel: 'Nextcloud address',
      hostHint: 'cloud.example.com',
      path: '/remote.php/dav',
      userLabel: 'User name',
      help: 'Create an app password under Settings → Security.'),
  CalDavPreset('Mailbox.org', url: 'https://dav.mailbox.org/'),
  CalDavPreset('Posteo', url: 'https://posteo.de:8443/'),
  CalDavPreset('GMX', url: 'https://caldav.gmx.net'),
  CalDavPreset('Yahoo',
      url: 'https://caldav.calendar.yahoo.com',
      help: 'Create an app password in your Yahoo account security settings.'),
  CalDavPreset('Other / self-hosted',
      hostLabel: 'Server address',
      hostHint: 'https://example.org/dav/',
      userLabel: 'User name',
      help: 'Radicale, Baikal, Synology, SOGo and other CalDAV servers.'),
];

class CalDavDialog extends StatefulWidget {
  const CalDavDialog({super.key, required this.account, this.initial});

  /// Where the login is saved.
  final CalendarAccount account;
  final CalDavConfig? initial;

  @override
  State<CalDavDialog> createState() => CalDavDialogState();
}

class CalDavDialogState extends State<CalDavDialog> {
  late CalDavPreset _preset = _guess(widget.initial?.url);
  late final _host = TextEditingController(text: _hostFrom(widget.initial?.url));
  late final _user = TextEditingController(text: widget.initial?.username);
  late final _pass = TextEditingController(text: widget.initial?.password);
  bool _busy = false;
  String? _error;

  static CalDavPreset _guess(String? url) {
    if (url == null) return calDavPresets.first;
    for (final p in calDavPresets) {
      if (p.url == url) return p;
    }
    if (url.endsWith('/remote.php/dav')) {
      return calDavPresets.firstWhere((p) => p.name == 'Nextcloud');
    }
    return calDavPresets.last;
  }

  String _hostFrom(String? url) {
    if (url == null) return '';
    final preset = _guess(url);
    if (preset.url != null) return '';
    if (preset.path.isNotEmpty && url.endsWith(preset.path)) {
      return Uri.parse(url).host;
    }
    return url;
  }

  @override
  void dispose() {
    _host.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  String get _url {
    if (_preset.url != null) return _preset.url!;
    var h = _host.text.trim();
    if (h.isEmpty) return '';
    if (!h.contains('://')) h = 'https://$h';
    while (h.endsWith('/')) {
      h = h.substring(0, h.length - 1);
    }
    // A pasted full address is used as is.
    if (_preset.path.isNotEmpty && !h.contains('/remote.php')) h += _preset.path;
    return h;
  }

  Future<void> _connect() async {
    final config =
        CalDavConfig(url: _url, username: _user.text.trim(), password: _pass.text);
    if (config.url.isEmpty || config.username.isEmpty || config.password.isEmpty) {
      setState(() => _error = tr('Please fill in every field.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (CalendarService.instance.accounts.isDuplicate(widget.account,
          url: config.url, user: config.username)) {
        throw CalendarException(tr('This account is already added.'));
      }
      final dav = widget.account.dav!;
      await dav.test(config);
      await dav.save(config);
      if (mounted) Navigator.pop(context, true);
    } on CalendarException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Add a calendar account')),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<CalDavPreset>(
            initialValue: _preset,
            isExpanded: true,
            decoration: InputDecoration(labelText: tr('Provider')),
            items: [
              for (final p in calDavPresets)
                DropdownMenuItem(value: p, child: Text(p.name)),
            ],
            onChanged: (p) => setState(() {
              _preset = p!;
              _error = null;
            }),
          ),
          if (_preset.asksHost)
            TextField(
              controller: _host,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                  labelText: _preset.hostLabel == null ? null : tr(_preset.hostLabel!), hintText: _preset.hostHint),
            ),
          TextField(
            controller: _user,
            autocorrect: false,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(labelText: tr(_preset.userLabel)),
          ),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: InputDecoration(labelText: tr('App password')),
          ),
          if (_preset.help != null) ...[
            const SizedBox(height: 12),
            Text(tr(_preset.help!),
                style: const TextStyle(fontSize: 12, color: Color(0xFF9A9A9F))),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(tr('Cancel'))),
        TextButton(
            onPressed: _busy ? null : _connect,
            child: Text(_busy ? tr('Connecting…') : tr('Connect'))),
      ],
    );
  }
}
