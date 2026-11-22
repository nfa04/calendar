import 'package:flutter/material.dart';

import 'package:file_picker/file_picker.dart';

import 'calendar/caldav_provider.dart';
import 'calendar/google_calendar_provider.dart';
import 'calendar/calendar_service.dart';
import 'effects_settings.dart';
import 'sync/sync_engine.dart';
import 'font_settings.dart';
import 'ink_book.dart';
import 'theme_settings.dart';
import 'l10n.dart';

/// Lets the user choose which device calendars appear in the planner.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _service = CalendarService.instance;

  bool _loading = true;
  bool _hasAccess = false;
  List<CalendarInfo> _calendars = const [];
  final Set<String> _visible = {};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool requestAccess = false}) async {
    setState(() => _loading = true);
    try {
      final granted = await _service.ensureAccess(prompt: requestAccess);
      final calendars = granted ? await _service.listCalendars() : <CalendarInfo>[];
      final visible = <String>{
        for (final c in calendars)
          if (await _service.isCalendarVisible(c.id)) c.id,
      };
      if (!mounted) return;
      setState(() {
        _hasAccess = granted;
        _calendars = calendars;
        _visible
          ..clear()
          ..addAll(visible);
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = tr('Could not load calendars.');
        _loading = false;
      });
    }
  }

  Future<void> _toggle(CalendarInfo c, bool value) async {
    setState(() => value ? _visible.add(c.id) : _visible.remove(c.id));
    await _service.setCalendarVisible(c.id, value);
  }

  static Color? _color(String? hex) {
    if (hex == null) return null;
    final h = hex.replaceFirst('#', '');
    final v = int.tryParse(h, radix: 16);
    if (v == null) return null;
    return Color(h.length <= 6 ? 0xFF000000 | v : v);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Settings'),
            style: TextStyle(fontWeight: FontWeight.w300)),
      ),
      body: ListView(
        children: [
          const _ThemeSection(),
          const _EffectsSection(),
          const _InkSection(),
          const _FontSection(),
          _CalDavSection(onChanged: _load),
          _GoogleSection(onChanged: _load),
          const _SyncSection(),
          ..._body(),
          if (_calendars.any((c) => !c.readOnly))
            _DefaultCalendar(calendars: _calendars),
        ],
      ),
    );
  }

  List<Widget> _body() {
    if (!_service.isAvailable) {
      return [_Message(
          tr('Device calendars are only available on Android and iOS.'))];
    }
    if (_loading) return const [Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator()))];
    if (_error != null) {
      return [_Message(_error!, actionLabel: tr('Retry'), onAction: _load)];
    }
    if (!_hasAccess) {
      return [_Message(
        tr('Allow calendar access to choose which calendars to show.'),
        actionLabel: tr('Allow access'),
        onAction: () => _load(requestAccess: true),
      )];
    }
    if (_calendars.isEmpty) {
      return [_Message(tr('No calendars found on this device.'))];
    }

    // Group by account, e.g. "me@gmail.com".
    final groups = <String, List<CalendarInfo>>{};
    for (final c in _calendars) {
      groups.putIfAbsent(c.accountName ?? tr('Other'), () => []).add(c);
    }
    return [
        Padding(
          padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Text(tr('CALENDARS'),
              style: TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
            child: Text(entry.key,
                style:
                    const TextStyle(fontSize: 13, color: Color(0xFF9A9A9F))),
          ),
          for (final c in entry.value)
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              secondary: Icon(Icons.circle,
                  size: 14, color: _color(c.colorHex) ?? Colors.grey),
              title: Text(c.name),
              value: _visible.contains(c.id),
              onChanged: (v) => _toggle(c, v),
            ),
        ],
    ];
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.actionLabel, this.onAction});

  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, textAlign: TextAlign.center),
            if (actionLabel != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Font choice: built-ins plus fonts imported from .ttf/.otf files.
class _FontSection extends StatelessWidget {
  const _FontSection();

  Future<void> _import(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf'],
      );
      final path = result.isEmpty ? null : result.first.path;
      if (path == null) return;
      await FontSettings.instance.import(path);
    } catch (e) {
      messenger.showSnackBar(
          SnackBar(content: Text(tr('Could not load that font file.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fonts = FontSettings.instance;
    return ListenableBuilder(
      listenable: fonts,
      builder: (context, _) {
        Widget tile(String label, String? family, {ImportedFont? font}) {
          final selected = fonts.selectedFamily == family;
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr(label), style: TextStyle(fontFamily: family)),
            leading: Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 20),
            trailing: font == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: tr('Remove font'),
                    onPressed: () => fonts.remove(font)),
            onTap: () => fonts.select(family),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
              child: Text(tr('FONT'),
                  style: TextStyle(
                      fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
            ),
            for (final b in FontSettings.builtIns) tile(b.$1, b.$2),
            for (final f in fonts.imported) tile(f.label, f.family, font: f),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: OutlinedButton.icon(
                onPressed: () => _import(context),
                icon: const Icon(Icons.upload_file, size: 18),
                label: Text(tr('Import font file (.ttf, .otf)')),
              ),
            ),
            const Divider(height: 32),
          ],
        );
      },
    );
  }
}

class _ThemeSection extends StatelessWidget {
  const _ThemeSection();

  @override
  Widget build(BuildContext context) {
    final settings = ThemeSettings.instance;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Text(tr('APPEARANCE'),
                style: TextStyle(
                    fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
          ),
          for (final (label, mode) in const [
            ('System', ThemeMode.system),
            ('Light', ThemeMode.light),
            ('Dark', ThemeMode.dark),
          ])
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr(label)),
              leading: Icon(
                  settings.mode == mode
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  size: 20),
              onTap: () => settings.select(mode),
            ),
          const Divider(height: 32),
        ],
      ),
    );
  }
}

class _InkSection extends StatelessWidget {
  const _InkSection();

  @override
  Widget build(BuildContext context) {
    final ink = InkSettings.instance;
    return ListenableBuilder(
      listenable: ink,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Text(tr('HANDWRITING'),
                style: TextStyle(
                    fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Draw with finger')),
            subtitle: Text(
                tr('Off: only a pen draws, fingers scroll and type.')),
            value: ink.fingerDraws,
            onChanged: ink.setFingerDraws,
          ),
          const Divider(height: 32),
        ],
      ),
    );
  }
}

/// Which calendar new events are added to.
class _DefaultCalendar extends StatefulWidget {
  const _DefaultCalendar({required this.calendars});
  final List<CalendarInfo> calendars;

  @override
  State<_DefaultCalendar> createState() => _DefaultCalendarState();
}

class _DefaultCalendarState extends State<_DefaultCalendar> {
  String? _id;

  @override
  void initState() {
    super.initState();
    CalendarService.instance.defaultCalendarId().then((v) {
      if (mounted) setState(() => _id = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final writable = widget.calendars.where((c) => !c.readOnly).toList();
    final value = writable.any((c) => c.id == _id) ? _id : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Row(children: [
        Expanded(child: Text(tr('New events go to'))),
        DropdownButton<String?>(
          value: value,
          items: [
            DropdownMenuItem(value: null, child: Text(tr('Default'))),
            for (final c in writable)
              DropdownMenuItem(
                  value: c.id,
                  child: Text('${c.name}${c.accountName == null ? '' : ' (${c.accountName})'}',
                      overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) {
            setState(() => _id = v);
            CalendarService.instance.setDefaultCalendarId(v);
          },
        ),
      ]),
    );
  }
}

/// CalDAV account: server address, user name and (app) password.
class _CalDavSection extends StatefulWidget {
  const _CalDavSection({required this.onChanged});
  final VoidCallback onChanged;

  @override
  State<_CalDavSection> createState() => _CalDavSectionState();
}

class _CalDavSectionState extends State<_CalDavSection> {
  final _dav = CalDavProvider.instance;

  Future<void> _edit() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _CalDavDialog(initial: _dav.config),
    );
    if (saved == true) {
      // A different server has a different copy of the notebook.
      await SyncEngine.instance.reset();
      SyncEngine.instance.syncNow();
      if (!mounted) return;
      setState(() {});
      widget.onChanged();
    }
  }

  Future<void> _remove() async {
    await _dav.save(null);
    await SyncEngine.instance.setEnabled(false);
    await SyncEngine.instance.reset();
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = _dav.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(24, 16, 24, 4),
          child: Text(tr('ACCOUNTS'),
              style: TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.cloud_sync_outlined),
          title: Text(c == null ? tr('Add a calendar account') : c.username),
          subtitle: Text(c == null
              ? tr('iCloud, Fastmail, Nextcloud and others')
              : c.url),
          onTap: _edit,
          trailing: c == null
              ? null
              : IconButton(
                  tooltip: tr('Remove account'),
                  icon: const Icon(Icons.close),
                  onPressed: _remove),
        ),
      ],
    );
  }
}

/// Google Calendar: sign in with a Google account (OAuth).
class _GoogleSection extends StatefulWidget {
  const _GoogleSection({required this.onChanged});
  final VoidCallback onChanged;

  @override
  State<_GoogleSection> createState() => _GoogleSectionState();
}

class _GoogleSectionState extends State<_GoogleSection> {
  final _google = GoogleCalendarProvider.instance;
  bool _busy = false;

  Future<void> _signIn() async {
    setState(() => _busy = true);
    try {
      await _google.signIn();
    } on CalendarException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    widget.onChanged();
  }

  Future<void> _signOut() async {
    await _google.signOut();
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    // Hidden in builds without a Google client id.
    if (!_google.supported && !_google.signedIn) return const SizedBox.shrink();
    final signedIn = _google.signedIn;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      leading: const Icon(Icons.event_outlined),
      title: Text(signedIn ? (_google.email ?? tr('Google account')) : tr('Add Google Calendar')),
      subtitle: Text(signedIn
          ? (_google.lastError ?? 'Google Calendar')
          : tr('Sign in with your Google account')),
      isThreeLine: signedIn && _google.lastError != null,
      onTap: signedIn ? null : _busy ? _google.cancelSignIn : _signIn,
      trailing: _busy
          ? const SizedBox(
              width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : signedIn
              ? IconButton(
                  tooltip: tr('Sign out'),
                  icon: const Icon(Icons.close),
                  onPressed: _signOut)
              : null,
    );
  }
}

/// A known CalDAV provider, so people don't have to look up server addresses.
class _Preset {
  const _Preset(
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

const _presets = <_Preset>[
  _Preset('iCloud',
      url: 'https://caldav.icloud.com',
      userLabel: 'Apple ID',
      help: 'Use an app-specific password, not your Apple ID password: '
          'appleid.apple.com → Sign-In and Security → App-Specific Passwords.'),
  _Preset('Fastmail',
      url: 'https://caldav.fastmail.com/dav/',
      help: 'Create an app password for CalDAV in Fastmail\'s '
          'Privacy & Security settings.'),
  _Preset('Nextcloud',
      hostLabel: 'Nextcloud address',
      hostHint: 'cloud.example.com',
      path: '/remote.php/dav',
      userLabel: 'User name',
      help: 'Create an app password under Settings → Security.'),
  _Preset('Mailbox.org', url: 'https://dav.mailbox.org/'),
  _Preset('Posteo', url: 'https://posteo.de:8443/'),
  _Preset('GMX', url: 'https://caldav.gmx.net'),
  _Preset('Yahoo',
      url: 'https://caldav.calendar.yahoo.com',
      help: 'Create an app password in your Yahoo account security settings.'),
  _Preset('Other / self-hosted',
      hostLabel: 'Server address',
      hostHint: 'https://example.org/dav/',
      userLabel: 'User name',
      help: 'Radicale, Baikal, Synology, SOGo and other CalDAV servers.'),
];

class _CalDavDialog extends StatefulWidget {
  const _CalDavDialog({this.initial});
  final CalDavConfig? initial;

  @override
  State<_CalDavDialog> createState() => _CalDavDialogState();
}

class _CalDavDialogState extends State<_CalDavDialog> {
  late _Preset _preset = _guess(widget.initial?.url);
  late final _host = TextEditingController(text: _hostFrom(widget.initial?.url));
  late final _user = TextEditingController(text: widget.initial?.username);
  late final _pass = TextEditingController(text: widget.initial?.password);
  bool _busy = false;
  String? _error;

  static _Preset _guess(String? url) {
    if (url == null) return _presets.first;
    for (final p in _presets) {
      if (p.url == url) return p;
    }
    if (url.endsWith('/remote.php/dav')) {
      return _presets.firstWhere((p) => p.name == 'Nextcloud');
    }
    return _presets.last;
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
      await CalDavProvider.instance.test(config);
      await CalDavProvider.instance.save(config);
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
          DropdownButtonFormField<_Preset>(
            initialValue: _preset,
            isExpanded: true,
            decoration: InputDecoration(labelText: tr('Provider')),
            items: [
              for (final p in _presets)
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

class _EffectsSection extends StatelessWidget {
  const _EffectsSection();

  @override
  Widget build(BuildContext context) {
    final fx = EffectsSettings.instance;
    return ListenableBuilder(
      listenable: fx,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Text(tr('PAPER AND EFFECTS'),
                style: TextStyle(
                    fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Page-turn animation')),
            subtitle: Text(
                tr('Curl the page when paging through weeks, months and years')),
            value: fx.pageTurn,
            onChanged: fx.setPageTurn,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Paper texture')),
            subtitle: Text(
                tr('Paper grain, stacked page edges and a shadow in the binding')),
            value: fx.paperTexture,
            onChanged: fx.setPaperTexture,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Page-turn sound')),
            subtitle: Text(tr('A paper rustle when a page turns')),
            value: fx.sounds,
            onChanged: fx.setSounds,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Writing sound')),
            subtitle: Text(tr('A pencil scratching as you write (experimental)')),
            value: fx.writingSound,
            onChanged: fx.setWritingSound,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Vibration')),
            subtitle: Text(
                tr('A light tap when a page turns (phones only; iPads have no vibration)')),
            value: fx.haptics,
            onChanged: fx.setHaptics,
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(24, 12, 24, 8),
            child: Text(tr('Paper colour')),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Wrap(spacing: 12, runSpacing: 8, children: [
              for (final t in PaperTone.values)
                ChoiceChip(
                  avatar: CircleAvatar(
                      backgroundColor: t.color,
                      child: Icon(Icons.circle_outlined,
                          size: 16, color: Colors.black.withValues(alpha: 0.18))),
                  label: Text(tr(t.label)),
                  selected: fx.tone == t,
                  onSelected: (_) => fx.setTone(t),
                ),
            ]),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(24, 6, 24, 0),
            child: Text(tr('Used in light mode; dark mode keeps its dark paper.'),
                style: TextStyle(fontSize: 12, color: Color(0xFF9A9A9F))),
          ),
          const Divider(height: 32),
        ],
      ),
    );
  }
}


/// Keeping the notebook (handwriting, notes, photos, pages) the same on every
/// device, in the CalDAV account.
class _SyncSection extends StatelessWidget {
  const _SyncSection();

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return tr('just now');
    if (d.inMinutes < 60) return tr('{n} min ago', {'n': d.inMinutes});
    if (d.inHours < 24) return tr('{n} h ago', {'n': d.inHours});
    return tr('{n} d ago', {'n': d.inDays});
  }

  @override
  Widget build(BuildContext context) {
    final sync = SyncEngine.instance;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final has = sync.backend?.ready ?? false;
        final status = !sync.enabled
            ? null
            : sync.running
                ? tr('Syncing…')
                : sync.error ??
                    (sync.lastSync == null
                        ? tr('Not synced yet')
                        : tr('Synced {when}', {'when': _ago(sync.lastSync!)}));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(24, 16, 24, 4),
              child: Text(tr('SYNC'),
                  style: TextStyle(
                      fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr('Sync the notebook')),
              subtitle: Text(has
                  ? tr('Handwriting, notes, photos and extra pages are kept in a '
                      'calendar called "Notebook data" on your account. '
                      'Please leave that calendar alone.')
                  : tr('Add a calendar account above first.')),
              value: sync.enabled && has,
              onChanged: has ? sync.setEnabled : null,
            ),
            if (status != null)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                dense: true,
                title: Text(status,
                    style: TextStyle(
                        color: sync.error == null
                            ? null
                            : Theme.of(context).colorScheme.error)),
                trailing: TextButton(
                    onPressed: sync.running ? null : sync.syncNow,
                    child: Text(tr('Sync now'))),
              ),
          ],
        );
      },
    );
  }
}
