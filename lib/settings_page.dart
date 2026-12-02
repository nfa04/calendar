import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:file_picker/file_picker.dart';

import 'package:flutter_contacts/flutter_contacts.dart' as contacts;

import 'account_setup.dart';
import 'calendar/accounts.dart';
import 'contact_accounts.dart';
import 'calendar/calendar_service.dart';
import 'effects_settings.dart';
import 'version.dart';
import 'export/export_style.dart';
import 'style_card.dart';
import 'signed_out_banner.dart';
import 'status_line.dart';
import 'problems.dart';
import 'sync/sync_engine.dart';
import 'font_settings.dart';
import 'ink_book.dart';
import 'reminders/reminders.dart';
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
        _error = tr('Could not load calendars: {error}', {'error': '$e'});
        _loading = false;
      });
    }
  }

  Future<void> _addCalendar() async {
    final made = await showDialog<bool>(
      context: context,
      builder: (_) => _NewCalendarDialog(
          targets: _service.creatableTargets,
          unset: _service.kindsWithoutAccount),
    );
    if (made == true) _load();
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
      body: Column(children: [
        // Stays above the list, so it is seen however far she has scrolled.
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Column(children: [SignedOutBanner(), StatusLine()]),
        ),
        Expanded(child: ListView(
        children: [
          const _ProblemsSection(),
          const _ThemeSection(),
          const _MonthViewSection(),
          const _EffectsSection(),
          const _InkSection(),
          const _FontSection(),
          _AccountsSection(onChanged: _load),
          const _SyncSection(),
          const _ContactAccountsSection(),
          if (_service.canWriteAttendees) const _InvitesSection(),
          const _RemindersSection(),
          ..._body(),
          if (!_loading && _service.creatableTargets.isNotEmpty)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              leading: const Icon(Icons.add),
              title: Text(tr('Add calendar')),
              subtitle: Text(tr('A new, empty calendar in an account of your choice')),
              onTap: _addCalendar,
            ),
          if (_calendars.any((c) => !c.readOnly))
            _DefaultCalendar(calendars: _calendars),
          // Which build this is, when something needs looking into.
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
            child: Text(tr('Version {version}', {'version': appVersion}),
                style: const TextStyle(fontSize: 12, color: Color(0xFF9A9A9F))),
          ),
        ],
      )),
      ]),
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

/// Whether months open as a list of days or as a grid.
class _MonthViewSection extends StatelessWidget {
  const _MonthViewSection();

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
            child: Text(tr('MONTH VIEW'),
                style: TextStyle(
                    fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
          ),
          for (final (label, grid) in const [('List', false), ('Calendar grid', true)])
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr(label)),
              leading: Icon(
                  fx.monthGrid == grid
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  size: 20),
              onTap: () => fx.setMonthGrid(grid),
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
        // Shrinks with a narrow screen (a long calendar name is cut short)
        // instead of running off its edge.
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: DropdownButton<String?>(
          isExpanded: true,
          value: value,
          items: [
            DropdownMenuItem(value: null, child: Text(tr('Default'))),
            for (final c in writable)
              DropdownMenuItem(
                  value: c.id,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 6,
                      height: 11,
                      margin: const EdgeInsets.only(right: 5),
                      decoration: BoxDecoration(
                        color: c.color ?? Colors.grey,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Flexible(
                      child: Text(
                          '${c.name}${c.accountName == null ? '' : ' (${c.accountName})'}',
                          overflow: TextOverflow.ellipsis),
                    ),
                  ])),
          ],
          onChanged: (v) {
            setState(() => _id = v);
            CalendarService.instance.setDefaultCalendarId(v);
          },
            ),
          ),
        ),
      ]),
    );
  }
}

/// All calendar accounts (CalDAV and Google), with buttons to add more.
class _AccountsSection extends StatefulWidget {
  const _AccountsSection({required this.onChanged});
  final VoidCallback onChanged;

  @override
  State<_AccountsSection> createState() => _AccountsSectionState();
}

class _AccountsSectionState extends State<_AccountsSection> {
  final _accounts = CalendarService.instance.accounts;

  /// The Google account being signed in, so the tap can cancel it.
  CalendarAccount? _signingIn;

  // An account signed out (or in again) while Settings is open shows at once.
  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _accounts.addListener(_refresh);
  }

  @override
  void dispose() {
    _accounts.removeListener(_refresh);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Future<void> _addCalDav([CalendarAccount? existing]) async {
    if (await AccountSetup.addCalDav(context, existing)) _changed();
  }

  Future<void> _addGoogle() async {
    final account = _signingIn;
    if (account != null) {
      // Tapped again while the browser is open: give up.
      await account.google!.cancelSignIn();
      return;
    }
    final problem =
        await AccountSetup.addGoogle((a) => setState(() => _signingIn = a));
    if (!mounted) return;
    setState(() => _signingIn = null);
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
    }
    widget.onChanged();
  }

  Future<void> _signInAgain(CalendarAccount account) async {
    final problem = await AccountSetup.signInAgain(account, context);
    if (!mounted) return;
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
    }
    _changed();
  }

  Future<void> _remove(CalendarAccount account) async {
    await AccountSetup.remove(account);
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final google = _accounts.slots.firstWhere((a) => a.google != null).google!;
    final googleSupported = google.supported;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
          child: Text(tr('ACCOUNTS'),
              style: const TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        for (final a in _accounts.slots)
          if (a.isSet || a.needsSignIn)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: Icon(a.dav != null
                ? Icons.cloud_sync_outlined
                : Icons.event_outlined),
            title: Text(a.label),
            subtitle: Text(a.needsSignIn
                ? tr('Signed out. Tap to sign in again.')
                : a.google?.lastError ?? a.detail),
            isThreeLine: a.google?.lastError != null &&
                !a.needsSignIn,
            onTap: a.needsSignIn
                ? () => _signInAgain(a)
                : a.dav != null
                    ? () => _addCalDav(a)
                    : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (a.needsSignIn)
                  TextButton(
                      onPressed: () => _signInAgain(a),
                      child: Text(tr('Sign in again'))),
                IconButton(
                    tooltip: a.dav != null ? tr('Remove account') : tr('Sign out'),
                    icon: const Icon(Icons.close),
                    onPressed: () => _remove(a)),
              ],
            ),
          ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.add),
          title: Text(tr('Add a calendar account')),
          subtitle: Text(kIsWeb
              ? tr('Most servers can\'t be reached from a browser; use the app instead.')
              : tr('iCloud, Fastmail, Nextcloud and others')),
          onTap: () => _addCalDav(),
        ),
        // Hidden in builds without a Google client id.
        if (googleSupported)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: const Icon(Icons.add),
            title: Text(tr('Add Google Calendar')),
            subtitle: Text(tr('Sign in with your Google account')),
            onTap: _addGoogle,
            trailing: _signingIn == null
                ? null
                : const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2)),
          ),
      ],
    );
  }
}

class _EffectsSection extends StatelessWidget {
  const _EffectsSection();

  @override
  Widget build(BuildContext context) {
    final fx = EffectsSettings.instance;
    // A single page (as the planner decides it: by the width now) always
    // slides, so there is no curl to choose. Only phones can vibrate (iPads
    // and computers can't).
    final singlePage = MediaQuery.sizeOf(context).width < 600;
    final canVibrate = MediaQuery.sizeOf(context).shortestSide < 600 &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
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
          if (!singlePage) ...[
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr('Page-turn animation')),
              subtitle: Text(
                  tr('Curl the page when paging through weeks, months and years')),
              value: fx.pageTurn,
              // Sliding pages don't curl, whatever this says.
              onChanged: fx.pageSlide ? null : fx.setPageTurn,
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr('Slide pages instead')),
              subtitle: Text(tr(
                  'Pages follow a finger or the mouse sideways, as on a phone')),
              value: fx.pageSlide,
              onChanged: fx.setPageSlide,
            ),
          ],
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Paper texture')),
            subtitle: Text(
                tr('Paper grain and a shadow in the binding')),
            value: fx.paperTexture,
            onChanged: fx.setPaperTexture,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Page edges')),
            subtitle: Text(tr('Stacked page edges at the sides and bottom, like a book')),
            value: fx.pageEdges,
            onChanged: fx.setPageEdges,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Fade the title')),
            subtitle: Text(tr('The week, month or year at the top fades into the next as the page turns or slides')),
            value: fx.titleFade,
            onChanged: fx.setTitleFade,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(tr('Outline around today')),
            subtitle: Text(tr('Frame the current day, besides the dot before its number')),
            value: fx.todayOutline,
            onChanged: fx.setTodayOutline,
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
          if (canVibrate)
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(tr('Vibration')),
              subtitle: Text(tr('A light tap when a page turns')),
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
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 24),
              initiallyExpanded: fx.pageStyle != ExportStyle.classic,
              title: Text(tr('More styles')),
              subtitle: Text(tr('Other looks for the pages: paper, dotted rules, tape and more'),
                  style: const TextStyle(fontSize: 12, color: Color(0xFF9A9A9F))),
              children: [
                SizedBox(
                  height: 124,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 19),
                    children: [
                      for (final st in ExportStyle.values)
                        if (st != ExportStyle.inkSaver)
                          StyleCard(
                            style: st,
                            selected: fx.pageStyle == st,
                            ink: Palette.ink,
                            muted: Palette.muted,
                            onTap: () => fx.setPageStyle(st),
                          ),
                    ],
                  ),
                ),
              ],
            ),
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

/// Chooses which contact accounts feed the people picker, e.g. to leave out
/// a work account and only suggest private contacts.
class _ContactAccountsSection extends StatefulWidget {
  const _ContactAccountsSection();

  @override
  State<_ContactAccountsSection> createState() =>
      _ContactAccountsSectionState();
}

class _ContactAccountsSectionState extends State<_ContactAccountsSection> {
  List<contacts.Account>? _accounts;
  Set<String> _off = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!contactsSupported) return;
    try {
      // Only looks: Settings must not pop up a permission question.
      final status = await contacts.FlutterContacts.permissions
          .check(contacts.PermissionType.read);
      if (status != contacts.PermissionStatus.granted &&
          status != contacts.PermissionStatus.limited) {
        return;
      }
      final accounts = await contacts.FlutterContacts.accounts.getAll();
      final off = await disabledContactAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _off = off;
      });
    } catch (e) {
      debugPrint('Could not list contact accounts: $e');
    }
  }

  String _title(contacts.Account a) {
    if (a.name.isNotEmpty) return a.name;
    return a.type.isNotEmpty ? a.type : tr('On this device');
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _accounts;
    if (accounts == null || accounts.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Text(tr('CONTACT ACCOUNTS'),
              style: const TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        for (final a in accounts)
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(_title(a)),
            subtitle: a.type.isNotEmpty && a.type != a.name ? Text(a.type) : null,
            value: !_off.contains(contactAccountKey(a)),
            onChanged: (v) async {
              final key = contactAccountKey(a);
              setState(() => v ? _off.remove(key) : _off.add(key));
              await setContactAccountEnabled(key, v);
            },
          ),
      ],
    );
  }
}

/// Whether adding people to an event really invites them.
class _InvitesSection extends StatefulWidget {
  const _InvitesSection();

  @override
  State<_InvitesSection> createState() => _InvitesSectionState();
}

class _InvitesSectionState extends State<_InvitesSection> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    CalendarService.instance.sendInvites().then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      title: Text(tr('Send invites')),
      subtitle: Text(tr(
          'Off: people you add are only noted in the event, nobody is emailed.')),
      value: _on,
      onChanged: (v) {
        setState(() => _on = v);
        CalendarService.instance.setSendInvites(v);
      },
    );
  }
}

/// For each source of events (the device's calendars, each account):
/// whether this app reminds of its events, or the source's own app. Also
/// what this device can do with reminders, and a test.
/// Everything that is wrong right now (same list as the status line); empty
/// when all is well, so then it isn't there at all.
class _ProblemsSection extends StatelessWidget {
  const _ProblemsSection();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ProblemCenter.instance,
        ConnectionStatus.instance,
      ]),
      builder: (context, _) {
        if (StatusEntry.current().isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('PROBLEMS'),
                  style: const TextStyle(
                      fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
              const SizedBox(height: 4),
              const ProblemList(),
            ],
          ),
        );
      },
    );
  }
}

class _RemindersSection extends StatefulWidget {
  const _RemindersSection();

  @override
  State<_RemindersSection> createState() => _RemindersSectionState();
}

class _RemindersSectionState extends State<_RemindersSection> {
  final _reminders = Reminders.instance;
  Map<String, bool> _fromApp = {};

  @override
  void initState() {
    super.initState();
    _reminders.addListener(_load);
    CalendarAccounts.instance.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _reminders.removeListener(_load);
    CalendarAccounts.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final m = {
      for (final s in _reminders.sources) s.key: await _reminders.fromApp(s.key),
    };
    if (mounted) setState(() => _fromApp = m);
  }

  void _say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  static String get _blocked =>
      tr('Notifications are turned off for this app. Allow them in the system settings.');

  /// The app that reminds when this one doesn't.
  static String _ownApp(CalendarAccount? a) => switch (a?.kind) {
        null => tr('Calendar app'),
        AccountKind.google => 'Google Calendar',
        AccountKind.caldav => tr('Its own app'),
      };

  @override
  Widget build(BuildContext context) {
    final d = _reminders.delivery;
    final sources = _reminders.sources;
    if (d == null || sources.isEmpty) return const SizedBox.shrink();
    final anyFromApp = _fromApp.values.any((v) => v);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
          child: Text(tr('REMINDERS'),
              style: const TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: Color(0xFF9A9A9F))),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            [
              tr('Choose which app reminds you of the events of each calendar. '
                  "If you choose this app, turn off the other app's notifications, "
                  'or you will be reminded twice.'),
              d.firesWhenClosed
                  ? tr('On this device reminders from this app come even when it is closed.')
                  : Reminders.instance.runsInBackground
                      ? tr('On this device the app keeps running in the background '
                          'when you close its window, so its reminders still come.')
                      : tr('On this device reminders from this app only come while it is open.'),
            ].join(' '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        for (final s in sources)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 4),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(s.label),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: true, label: Text(tr('This app'))),
                    ButtonSegment(
                        value: false,
                        label: Text(_ownApp(CalendarAccounts.instance.set
                            .where((a) => a.key == s.key)
                            .firstOrNull))),
                  ],
                  selected: {_fromApp[s.key] ?? ReminderSource.fromAppByDefault(s.key)},
                  onSelectionChanged: (v) async {
                    final on = v.single;
                    setState(() => _fromApp[s.key] = on);
                    final allowed = await _reminders.setFromApp(s.key, on);
                    if (!allowed && mounted) _say(_blocked);
                  },
                ),
              ],
            ),
          ),
        if (anyFromApp)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: const Icon(Icons.notifications_active_outlined),
            title: Text(tr('Send a test reminder')),
            subtitle: Text(tr('Comes in 10 seconds')),
            onTap: () async {
              final allowed = await _reminders.sendTest();
              if (mounted) _say(allowed ? tr('Test reminder in 10 seconds…') : _blocked);
            },
          ),
      ],
    );
  }
}

/// Asks for a name, an account and a colour, then creates the calendar.
class _NewCalendarDialog extends StatefulWidget {
  const _NewCalendarDialog({required this.targets, required this.unset});

  /// Where a calendar can be made now, and the kinds of account to set up
  /// first (shown greyed out).
  final List<CalendarTarget> targets;
  final List<AccountKind> unset;

  @override
  State<_NewCalendarDialog> createState() => _NewCalendarDialogState();
}

class _NewCalendarDialogState extends State<_NewCalendarDialog> {
  static const _colors = [
    '#D50000', '#F4511E', '#F6BF26', '#33B679', '#039BE5', '#7986CB', '#8E24AA', '#616161',
  ];

  final _name = TextEditingController();
  late String _target = widget.targets.first.id;
  String _color = _colors[4];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = tr('Give the calendar a name.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await CalendarService.instance.createCalendar(
          name: _name.text, colorHex: _color, target: _target);
      if (mounted) Navigator.pop(context, true);
    } on CalendarException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = tr(e.message);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Add calendar')),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _name,
            autofocus: true,
            enabled: !_busy,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: tr('Name')),
            onSubmitted: (_) => _create(),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _target,
            isExpanded: true,
            decoration: InputDecoration(labelText: tr('Create in')),
            items: [
              for (final t in widget.targets)
                DropdownMenuItem(
                    value: t.id,
                    child: Text(t.label, overflow: TextOverflow.ellipsis)),
              for (final k in widget.unset)
                DropdownMenuItem(
                  value: k.name,
                  enabled: false,
                  child: Text(
                      '${k == AccountKind.caldav ? 'CalDAV' : 'Google'} – ${tr('set up the account first')}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFF9A9A9F))),
                ),
            ],
            onChanged: _busy ? null : (t) => setState(() => _target = t ?? _target),
          ),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in _colors)
              InkResponse(
                onTap: _busy ? null : () => setState(() => _color = c),
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: _SettingsPageState._color(c),
                  child: _color == c
                      ? const Icon(Icons.check, size: 16, color: Colors.white)
                      : null,
                ),
              ),
          ]),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(tr('Cancel'))),
        FilledButton(
            onPressed: _busy ? null : _create,
            child: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(tr('Create'))),
      ],
    );
  }
}
