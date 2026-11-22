part of 'week_spread.dart';

/// Creates an event for a day. Throws [CalendarException] on failure.
typedef CreateEvent = Future<void> Function({
  required String title,
  required DateTime start,
  required DateTime end,
  required bool isAllDay,
  required List<Attendee> attendees,
  String? calendarId,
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
  List<CalendarInfo> _calendars = const [];
  String? _calendarId;

  @override
  void initState() {
    super.initState();
    _loadCalendars();
    _title.addListener(() => setState(() {}));
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _title.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadCalendars() async {
    try {
      final service = CalendarService.instance;
      final all = await service.listCalendars();
      final saved = await service.defaultCalendarId();
      if (!mounted) return;
      final writable = all.where((c) => !c.readOnly).toList();
      setState(() {
        _calendars = writable;
        _calendarId = writable.any((c) => c.id == saved) ? saved : null;
      });
    } catch (_) {
      // No calendars to choose from; the backend's default is used.
    }
  }

  CalendarInfo? get _chosen {
    for (final c in _calendars) {
      if (c.id == _calendarId) return c;
    }
    return null;
  }

  bool get _canSave => _title.text.trim().isNotEmpty && !_saving;

  Future<void> _pickTimes() async {
    final start = await showTimePicker(
      context: context,
      initialTime: _start ?? const TimeOfDay(hour: 9, minute: 0),
      helpText: tr('START TIME'),
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      initialTime: _end ?? TimeOfDay(hour: (start.hour + 1) % 24, minute: start.minute),
      helpText: tr('END TIME'),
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
        calendarId: _calendarId,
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
            .showSnackBar(SnackBar(content: Text(tr('Could not add event: {error}', {'error': err}))));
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
                timed ? '${_hm(_start!)}–${_hm(_end!)}' : (active ? tr('All day') : tr('+ time')),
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
                hintText: tr('New event…'),
                hintStyle: TextStyle(fontSize: 14, color: _mutedColor),
              ),
            ),
          ),
          // On desktop/web a click outside the field unfocuses it, which would
          // hide these buttons before the click lands. TextFieldTapRegion
          // makes clicks on them count as "inside" the field.
          if (_calendars.length > 1 && active)
            TextFieldTapRegion(
              child: PopupMenuButton<String>(
                tooltip: tr('Calendar: {name}', {'name': _chosen?.name ?? tr('default')}),
                padding: EdgeInsets.zero,
                color: _paperColor,
                onSelected: (id) {
                  setState(() => _calendarId = id);
                  CalendarService.instance.setDefaultCalendarId(id);
                },
                itemBuilder: (_) => [
                  for (final c in _calendars)
                    CheckedPopupMenuItem<String>(
                      value: c.id,
                      checked: c.id == _calendarId,
                      child: Text(
                          c.accountName == null ? c.name : '${c.name} · ${c.accountName}',
                          style: TextStyle(color: _inkColor)),
                    ),
                ],
                child: SizedBox(
                  width: 30,
                  height: _lineHeight,
                  child: Icon(Icons.event_note_outlined,
                      size: 18,
                      color: _chosen == null ? _mutedColor : _inkColor),
                ),
              ),
            ),
          if (widget.canInvite && active)
            TextFieldTapRegion(
              child: _MiniButton(
                icon: Icons.person_add_alt_outlined,
                badge: _people.length,
                tooltip: tr('People'),
                onTap: _pickPeople,
              ),
            ),
          if (_title.text.trim().isNotEmpty)
            TextFieldTapRegion(
              child: _MiniButton(
                  icon: Icons.check,
                  tooltip: tr('Add event'),
                  onTap: _canSave ? _submit : null),
            ),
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
        setState(() => _error = tr('Enter an email address'));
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
            Text(tr('People'), style: TextStyle(fontSize: 16, color: _inkColor)),
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              onSubmitted: (_) => _add(),
              decoration: InputDecoration(
                hintText: tr('Search contacts or enter an email'),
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
              Text(searching ? tr('CONTACTS') : tr('RECENT'),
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
              Text(tr('Allow contacts access in system settings to search your contacts.'),
                  style: TextStyle(fontSize: 12, color: _mutedColor)),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: _done, child: Text(tr('Done'))),
            ),
          ],
        ),
      ),
    );
  }
}


// --- Editing -----------------------------------------------------------------

class _EventEdit {
  const _EventEdit.delete()
      : delete = true,
        title = null,
        start = null,
        end = null,
        isAllDay = null,
        description = null,
        location = null,
        attendees = null;
  const _EventEdit.save({
    required String this.title,
    this.start,
    this.end,
    this.isAllDay,
    this.description,
    this.location,
    this.attendees,
  }) : delete = false;

  final bool delete;

  /// Times are null when unchanged (so repeating CalDAV events, whose time
  /// can't be edited, still accept a new title).
  final String? title;
  final DateTime? start, end;
  final bool? isAllDay;

  /// Null = unchanged; empty = cleared.
  final String? description, location;
  final List<Attendee>? attendees;
}

Future<_EventEdit?> _editEventSheet(BuildContext context, CalendarEvent event) {
  return showModalBottomSheet<_EventEdit>(
    context: context,
    isScrollControlled: true,
    backgroundColor: _paperColor,
    showDragHandle: true,
    builder: (_) => _EditEventSheet(event: event),
  );
}

class _EditEventSheet extends StatefulWidget {
  const _EditEventSheet({required this.event});
  final CalendarEvent event;

  @override
  State<_EditEventSheet> createState() => _EditEventSheetState();
}

class _EditEventSheetState extends State<_EditEventSheet> {
  late final _title = TextEditingController(text: widget.event.title);
  late final _location = TextEditingController(text: widget.event.location);
  late final _notes = TextEditingController(text: widget.event.description);
  late List<Attendee> _people = [...widget.event.attendees];
  final _canInvite = CalendarService.instance.canWriteAttendees;
  late bool _allDay = widget.event.isAllDay;
  late DateTime _start = widget.event.start;
  // For all-day events the stored end is the midnight after the last day;
  // edit the last day itself.
  late DateTime _end = widget.event.isAllDay
      ? DateTime(widget.event.end.year, widget.event.end.month,
          widget.event.end.day - 1)
      : widget.event.end;
  bool _confirmDelete = false;

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickPeople() async {
    final picked = await _pickPeopleSheet(context, _people);
    if (picked != null && mounted) setState(() => _people = picked);
  }

  static String _date(DateTime d) =>
      '${shortDay(d.weekday)} ${d.day} ${shortMonth(d.month)} ${d.year}';

  Future<void> _pickDate(bool start) async {
    final cur = start ? _start : _end;
    final d = await showDatePicker(
      context: context,
      initialDate: cur,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    setState(() {
      final moved = DateTime(d.year, d.month, d.day, cur.hour, cur.minute);
      if (start) {
        // Keep the duration.
        final len = _end.difference(_start);
        _start = moved;
        _end = moved.add(len);
      } else {
        _end = moved;
      }
    });
  }

  Future<void> _pickTime(bool start) async {
    final cur = start ? _start : _end;
    final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: cur.hour, minute: cur.minute));
    if (t == null) return;
    setState(() {
      final moved = DateTime(cur.year, cur.month, cur.day, t.hour, t.minute);
      if (start) {
        final len = _end.difference(_start);
        _start = moved;
        _end = moved.add(len);
      } else {
        _end = moved;
      }
    });
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    DateTime start, end;
    if (_allDay) {
      start = DateTime(_start.year, _start.month, _start.day);
      var last = DateTime(_end.year, _end.month, _end.day);
      if (last.isBefore(start)) last = start;
      end = DateTime(last.year, last.month, last.day + 1);
    } else {
      start = _start;
      end = _end.isAfter(_start) ? _end : _start.add(const Duration(hours: 1));
    }
    final o = widget.event;
    final timeChanged =
        start != o.start || end != o.end || _allDay != o.isAllDay;
    final peopleChanged = _people.length != o.attendees.length ||
        !_people.every(o.attendees.contains);
    Navigator.pop(
        context,
        _EventEdit.save(
          title: title,
          start: timeChanged ? start : null,
          end: timeChanged ? end : null,
          isAllDay: timeChanged ? _allDay : null,
          location: _location.text.trim() == (o.location ?? '')
              ? null
              : _location.text.trim(),
          description:
              _notes.text.trim() == (o.description ?? '') ? null : _notes.text.trim(),
          attendees: peopleChanged ? _people : null,
        ));
  }

  Widget _row(String label, DateTime v, bool start) => Row(children: [
        SizedBox(
            width: 52,
            child: Text(label,
                style: TextStyle(fontSize: 12, color: _mutedColor))),
        TextButton(onPressed: () => _pickDate(start), child: Text(_date(v))),
        if (!_allDay)
          TextButton(onPressed: () => _pickTime(start), child: Text(_hm(TimeOfDay(hour: v.hour, minute: v.minute)))),
      ]);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Edit event'),
                  style: TextStyle(fontSize: 16, color: _inkColor)),
              const SizedBox(height: 12),
              TextField(
                controller: _title,
                decoration:
                    InputDecoration(hintText: tr('Title'), isDense: true),
                onSubmitted: (_) => _save(),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('All day')),
                value: _allDay,
                onChanged: (v) => setState(() => _allDay = v),
              ),
              _row(tr('Starts'), _start, true),
              _row(tr('Ends'), _end, false),
              TextField(
                controller: _location,
                decoration: InputDecoration(
                    hintText: tr('Location'),
                    isDense: true,
                    prefixIcon: Icon(Icons.place_outlined, size: 18)),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _notes,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                    hintText: tr('Notes'),
                    isDense: true,
                    prefixIcon: Icon(Icons.notes, size: 18)),
              ),
              if (_canInvite)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Expanded(
                      child: Wrap(spacing: 8, runSpacing: 4, children: [
                        for (final p in _people)
                          InputChip(
                            label: Text(p.name ?? p.email),
                            backgroundColor: _paperColor,
                            onDeleted: () => setState(() => _people.remove(p)),
                          ),
                        if (_people.isEmpty)
                          Text(tr('No guests'),
                              style:
                                  TextStyle(fontSize: 12, color: _mutedColor)),
                      ]),
                    ),
                    IconButton(
                        tooltip: tr('Guests'),
                        icon: const Icon(Icons.person_add_alt_outlined),
                        onPressed: _pickPeople),
                  ]),
                ),
              const SizedBox(height: 8),
              Row(children: [
                if (_confirmDelete) ...[
                  TextButton(
                    style: TextButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error),
                    onPressed: () =>
                        Navigator.pop(context, const _EventEdit.delete()),
                    child: Text(tr('Really delete')),
                  ),
                  TextButton(
                      onPressed: () => setState(() => _confirmDelete = false),
                      child: Text(tr('Keep'))),
                ] else
                  TextButton(
                    onPressed: () => setState(() => _confirmDelete = true),
                    child: Text(tr('Delete')),
                  ),
                const Spacer(),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(tr('Cancel'))),
                TextButton(onPressed: _save, child: Text(tr('Save'))),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}


/// The events of one day, each tappable to edit. Pops the chosen
/// [CalendarEvent], `true` for "open the week", or null.
Future<Object?> _dayEventsSheet(
    BuildContext context, DateTime date, List<CalendarEvent> events) {
  return showModalBottomSheet<Object>(
    context: context,
    backgroundColor: _paperColor,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                '${dayNames[date.weekday - 1]}, ${monthDay(date)}',
                style: TextStyle(fontSize: 16, color: _inkColor)),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final e in events)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: SizedBox(
                      width: 48,
                      child: Text(
                          e.isAllDay ? tr('All day') : _hm(TimeOfDay.fromDateTime(e.start)),
                          style: TextStyle(fontSize: 12, color: _mutedColor)),
                    ),
                    title: Text(e.title.isEmpty ? tr('(No title)') : e.title),
                    trailing: const Icon(Icons.edit_outlined, size: 16),
                    onTap: () => Navigator.pop(ctx, e),
                  ),
              ]),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(tr('Open week'))),
            ),
          ],
        ),
      ),
    ),
  );
}
