import 'package:flutter/material.dart';

import 'package:file_picker/file_picker.dart';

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
          ..._body(),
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
