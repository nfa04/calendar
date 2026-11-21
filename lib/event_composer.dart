part of 'week_spread.dart';

/// Creates an event for a day. Throws [CalendarException] on failure.
typedef CreateEvent = Future<void> Function({
  required String title,
  required DateTime start,
  required DateTime end,
  required bool isAllDay,
  required List<Attendee> attendees,
});

String _hm(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// The "write a new event here" ruled line of a day: a time chip (all day
/// until a time is chosen), the title field, and a people button. Enter or
/// the check button creates the event.
class _EventComposer extends StatefulWidget {
  const _EventComposer({
    super.key,
    required this.date,
    required this.onCreate,
    required this.canInvite,
  });

  final DateTime date;
  final CreateEvent onCreate;
  final bool canInvite;

  @override
  State<_EventComposer> createState() => _EventComposerState();
}

class _EventComposerState extends State<_EventComposer> {
  final _title = TextEditingController();
  final _focus = FocusNode();
  TimeOfDay? _start, _end; // both null = all day
  List<Attendee> _people = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _title.addListener(() => setState(() {}));
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _title.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _canSave => _title.text.trim().isNotEmpty && !_saving;

  Future<void> _pickTimes() async {
    final start = await showTimePicker(
      context: context,
      initialTime: _start ?? const TimeOfDay(hour: 9, minute: 0),
      helpText: 'START TIME',
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      initialTime: _end ?? TimeOfDay(hour: (start.hour + 1) % 24, minute: start.minute),
      helpText: 'END TIME',
    );
    if (end == null || !mounted) return;
    setState(() {
      _start = start;
      _end = end;
    });
  }

  Future<void> _pickPeople() async {
    final picked = await _pickPeopleSheet(context, _people);
    if (picked != null && mounted) setState(() => _people = picked);
  }

  Future<void> _submit() async {
    if (!_canSave) return;
    final d = widget.date;
    final s = _start, e = _end;
    final allDay = s == null || e == null;
    final start = allDay
        ? DateTime(d.year, d.month, d.day)
        : DateTime(d.year, d.month, d.day, s.hour, s.minute);
    var end = allDay
        ? DateTime(d.year, d.month, d.day + 1)
        : DateTime(d.year, d.month, d.day, e.hour, e.minute);
    // An end at or before the start means it runs past midnight.
    if (!allDay && !end.isAfter(start)) {
      end = DateTime(d.year, d.month, d.day + 1, e.hour, e.minute);
    }
    setState(() => _saving = true);
    try {
      await widget.onCreate(
        title: _title.text.trim(),
        start: start,
        end: end,
        isAllDay: allDay,
        attendees: _people,
      );
      if (!mounted) return;
      setState(() {
        _title.clear();
        _start = _end = null;
        _people = [];
      });
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not add event: $err')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final timed = _start != null && _end != null;
    final active = _focus.hasFocus || _title.text.isNotEmpty;
    return SizedBox(
      height: _lineHeight,
      child: Row(
        children: [
          InkWell(
            onTap: _pickTimes,
            onLongPress: timed ? () => setState(() => _start = _end = null) : null,
            child: SizedBox(
              width: 92,
              child: Text(
                timed ? '${_hm(_start!)}–${_hm(_end!)}' : (active ? 'All day' : '+ time'),
                style: TextStyle(
                    fontSize: 12,
                    color: timed ? _inkColor : _mutedColor,
                    decoration: TextDecoration.underline,
                    decorationColor: _ruleColor),
              ),
            ),
          ),
          Expanded(
            child: TextField(
              controller: _title,
              focusNode: _focus,
              enabled: !_saving,
              onSubmitted: (_) => _submit(),
              textInputAction: TextInputAction.done,
              cursorColor: _accentColor,
              style: TextStyle(fontSize: 14, color: _inkColor),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'New event…',
                hintStyle: TextStyle(fontSize: 14, color: _mutedColor),
              ),
            ),
          ),
          if (widget.canInvite && active)
            _MiniButton(
              icon: Icons.person_add_alt_outlined,
              badge: _people.length,
              tooltip: 'People',
              onTap: _pickPeople,
            ),
          if (_title.text.trim().isNotEmpty)
            _MiniButton(
                icon: Icons.check, tooltip: 'Add event', onTap: _canSave ? _submit : null),
        ],
      ),
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton(
      {required this.icon, required this.tooltip, this.onTap, this.badge = 0});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 30,
          height: _lineHeight,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: 18, color: onTap == null ? _mutedColor : _inkColor),
              if (badge > 0)
                Positioned(
                  right: 2,
                  top: 1,
                  child: Text('$badge',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: _inkColor)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

const _recentPeopleKey = 'recent_people';

/// Bottom sheet to build a guest list. Returns the list, or null if dismissed.
Future<List<Attendee>?> _pickPeopleSheet(
    BuildContext context, List<Attendee> current) {
  return showModalBottomSheet<List<Attendee>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: _paperColor,
    showDragHandle: true,
    builder: (_) => _PeopleSheet(initial: current),
  );
}

class _PeopleSheet extends StatefulWidget {
  const _PeopleSheet({required this.initial});
  final List<Attendee> initial;

  @override
  State<_PeopleSheet> createState() => _PeopleSheetState();
}

class _PeopleSheetState extends State<_PeopleSheet> {
  late final List<Attendee> _people = [...widget.initial];
  List<Attendee> _recent = [];
  List<Attendee> _contacts = [];
  bool _contactsDenied = false;
  final _input = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _input.addListener(() => setState(() {}));
    _loadRecent();
    _loadContacts();
  }

  /// Device contacts with an email address. Silently skipped on platforms
  /// without a contacts backend or when permission is refused.
  Future<void> _loadContacts() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    try {
      final status = await contacts.FlutterContacts.permissions
          .request(contacts.PermissionType.read);
      if (status != contacts.PermissionStatus.granted &&
          status != contacts.PermissionStatus.limited) {
        if (mounted) setState(() => _contactsDenied = true);
        return;
      }
      final all = await contacts.FlutterContacts.getAll(properties: {
        contacts.ContactProperty.name,
        contacts.ContactProperty.email,
      });
      final people = <Attendee>[
        for (final c in all)
          if (c.emails.isNotEmpty)
            Attendee(email: c.emails.first.address, name: c.displayName),
      ]..sort((a, b) => (a.name ?? a.email)
          .toLowerCase()
          .compareTo((b.name ?? b.email).toLowerCase()));
      if (mounted) setState(() => _contacts = people);
    } catch (e) {
      debugPrint('Could not load contacts: $e');
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = [
        for (final e in prefs.getStringList(_recentPeopleKey) ?? const <String>[])
          Attendee(email: e),
      ];
      if (mounted) setState(() => _recent = list);
    } catch (_) {}
  }

  static final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  /// Accepts `ada@x.org` or `Ada <ada@x.org>`.
  void _add([Attendee? known]) {
    var a = known;
    if (a == null) {
      final text = _input.text.trim();
      if (text.isEmpty) return;
      final m = RegExp(r'^(.*?)\s*<([^>]+)>$').firstMatch(text);
      final email = (m?.group(2) ?? text).trim();
      final name = m?.group(1)?.trim();
      if (!_emailRe.hasMatch(email)) {
        setState(() => _error = 'Enter an email address');
        return;
      }
      a = Attendee(email: email, name: name == null || name.isEmpty ? null : name);
    }
    setState(() {
      _error = null;
      if (!_people.contains(a)) _people.add(a!);
      _input.clear();
    });
  }

  Future<void> _done() async {
    _add(); // include whatever is typed
    if (_error != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final emails = {
        for (final p in _people) p.email,
        ..._recent.map((p) => p.email),
      }.take(20).toList();
      await prefs.setStringList(_recentPeopleKey, emails);
    } catch (_) {}
    if (mounted) Navigator.pop(context, _people);
  }

  @override
  Widget build(BuildContext context) {
    final query = _input.text.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final suggestions = (searching
            ? _contacts.where((c) =>
                (c.name ?? '').toLowerCase().contains(query) ||
                c.email.toLowerCase().contains(query))
            : _recent)
        .where((r) => !_people.contains(r))
        .toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('People', style: TextStyle(fontSize: 16, color: _inkColor)),
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              onSubmitted: (_) => _add(),
              decoration: InputDecoration(
                hintText: 'Search contacts or enter an email',
                errorText: _error,
                isDense: true,
                suffixIcon:
                    IconButton(icon: const Icon(Icons.add), onPressed: () => _add()),
              ),
            ),
            if (_people.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final p in _people)
                    InputChip(
                      label: Text(p.name ?? p.email),
                      backgroundColor: _paperColor,
                      onDeleted: () => setState(() => _people.remove(p)),
                    ),
                ],
              ),
            ],
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(searching ? 'CONTACTS' : 'RECENT',
                  style: TextStyle(
                      fontSize: 11, letterSpacing: 1.2, color: _mutedColor)),
              if (searching)
                for (final p in suggestions.take(5))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(p.name ?? p.email),
                    subtitle: p.name == null ? null : Text(p.email),
                    onTap: () => _add(p),
                  )
              else
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in suggestions.take(8))
                      ActionChip(
                        label: Text(p.email),
                        backgroundColor: _paperColor,
                        onPressed: () => _add(p),
                      ),
                  ],
                ),
            ] else if (_contactsDenied && !searching) ...[
              const SizedBox(height: 12),
              Text('Allow contacts access in system settings to search your contacts.',
                  style: TextStyle(fontSize: 12, color: _mutedColor)),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: _done, child: const Text('Done')),
            ),
          ],
        ),
      ),
    );
  }
}
