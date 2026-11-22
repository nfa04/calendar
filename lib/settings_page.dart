import 'package:flutter/material.dart';

import 'package:file_picker/file_picker.dart';

import 'calendar/caldav_provider.dart';
import 'calendar/calendar_service.dart';
import 'font_settings.dart';
import 'ink_book.dart';
import 'theme_settings.dart';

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
        _error = 'Could not load calendars.';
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
        title: const Text('Settings',
            style: TextStyle(fontWeight: FontWeight.w300)),
      ),
      body: ListView(
        children: [
          const _ThemeSection(),
          const _InkSection(),
          const _FontSection(),
          _CalDavSection(onChanged: _load),
          ..._body(),
          if (_calendars.any((c) => !c.readOnly))
            _DefaultCalendar(calendars: _calendars),
        ],
      ),
    );
  }

  List<Widget> _body() {
    if (!_service.isAvailable) {
      return [const _Message(
          'Device calendars are only available on Android and iOS.')];
    }
    if (_loading) return const [Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator()))];
    if (_error != null) {
      return [_Message(_error!, actionLabel: 'Retry', onAction: _load)];
    }
    if (!_hasAccess) {
      return [_Message(
        'Allow calendar access to choose which calendars to show.',
        actionLabel: 'Allow access',
        onAction: () => _load(requestAccess: true),
      )];
    }
    if (_calendars.isEmpty) {
      return [const _Message('No calendars found on this device.')];
    }

    // Group by account, e.g. "me@gmail.com".
    final groups = <String, List<CalendarInfo>>{};
    for (final c in _calendars) {
      groups.putIfAbsent(c.accountName ?? 'Other', () => []).add(c);
    }
    return [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Text('CALENDARS',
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
          const SnackBar(content: Text('Could not load that font file.')));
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
            title: Text(label, style: TextStyle(fontFamily: family)),
            leading: Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 20),
            trailing: font == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove font',
                    onPressed: () => fonts.remove(font)),
            onTap: () => fonts.select(family),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
              child: Text('FONT',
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
                label: const Text('Import font file (.ttf, .otf)'),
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
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Text('APPEARANCE',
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
              title: Text(label),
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
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Text('HANDWRITING',
                style: TextStyle(
                    fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: const Text('Draw with finger'),
            subtitle: const Text(
                'Off: only a pen draws, fingers scroll and type.'),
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
        const Expanded(child: Text('New events go to')),
        DropdownButton<String?>(
          value: value,
          items: [
            const DropdownMenuItem(value: null, child: Text('Default')),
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
      setState(() {});
      widget.onChanged();
    }
  }

  Future<void> _remove() async {
    await _dav.save(null);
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
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 16, 24, 4),
          child: Text('ACCOUNTS',
              style: TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.cloud_sync_outlined),
          title: Text(c == null ? 'Add a calendar account' : c.username),
          subtitle: Text(c == null
              ? 'iCloud, Fastmail, Nextcloud and others'
              : c.url),
          onTap: _edit,
          trailing: c == null
              ? null
              : IconButton(
                  tooltip: 'Remove account',
                  icon: const Icon(Icons.close),
                  onPressed: _remove),
        ),
      ],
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
      setState(() => _error = 'Please fill in every field.');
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
      title: const Text('Add a calendar account'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<_Preset>(
            initialValue: _preset,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Provider'),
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
                  labelText: _preset.hostLabel, hintText: _preset.hostHint),
            ),
          TextField(
            controller: _user,
            autocorrect: false,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(labelText: _preset.userLabel),
          ),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'App password'),
          ),
          if (_preset.help != null) ...[
            const SizedBox(height: 12),
            Text(_preset.help!,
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
            child: const Text('Cancel')),
        TextButton(
            onPressed: _busy ? null : _connect,
            child: Text(_busy ? 'Connecting…' : 'Connect')),
      ],
    );
  }
}
