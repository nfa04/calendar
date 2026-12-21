part of 'week_spread.dart';

/// Creates an event for a day. Throws [CalendarException] on failure.
typedef CreateEvent = Future<void> Function({
  required String title,
  required DateTime start,
  required DateTime end,
  required bool isAllDay,
  required List<Attendee> attendees,
  String? calendarId,
  String? description,
  String? location,
  EventExtras extras,
});

String _hm(TimeOfDay t) => hourMinute(t.hour, t.minute);

/// Whether [e] runs over more than its first day (then only the details
/// sheet can change its time).
bool _multiDay(CalendarEvent e) => e.isAllDay
    ? e.end.difference(e.start) > const Duration(hours: 25)
    : e.end.difference(e.start) >= const Duration(hours: 24);

/// What changes in [o]'s description and guest list when its people become
/// [people] and its own notes [notes]. People who can't be invited (or
/// everyone, with invites off) are noted in the description.
({String? description, List<Attendee>? attendees}) _peopleEdit(
    CalendarEvent o, List<Attendee> people, String notes, bool canInvite) {
  final before = eventPeople(o);
  final peopleChanged =
      people.length != before.length || !people.every(before.contains);
  final noted = [
    for (final a in people)
      if (!canInvite || a.isNameOnly) a,
  ];
  final description = descriptionWithPeople(notes, noted);
  return (
    description: description != (o.description ?? '').trim() ? description : null,
    attendees: peopleChanged && canInvite ? people : null,
  );
}

/// A day's ruled line for writing an event: a time chip (all day until a
/// time is chosen), the title, and buttons for the calendar and the details
/// sheet (people, notes, reminders, removing…). Enter or the check button
/// saves.
///
/// Without [editing] it writes a new event; with it, it edits that one in
/// place (the line it was shown on), and [onClose] ends the editing, saved
/// or not (tapping elsewhere leaves it unchanged).
class _EventComposer extends StatefulWidget {
  const _EventComposer({
    super.key,
    required this.date,
    required this.onCreate,
    this.editing,
    this.onSave,
    this.onClose,
  });

  final DateTime date;
  final CreateEvent onCreate;
  final CalendarEvent? editing;

  /// Applies the changes to [editing] (or deletes it).
  final Future<void> Function(EventEdit edit)? onSave;
  final VoidCallback? onClose;

  @override
  State<_EventComposer> createState() => _EventComposerState();
}

class _EventComposerState extends State<_EventComposer> {
  late final _title = TextEditingController(text: widget.editing?.title);
  final _focus = FocusNode();
  TimeOfDay? _start, _end; // both null = all day
  bool _saving = false;
  List<CalendarInfo> _calendars = const [];
  String? _calendarId;

  /// A picker or sheet is open: the field losing focus to it is not the end
  /// of editing.
  bool _busy = false;

  /// Where a finger came down outside the line: lifting it there (a tap,
  /// not a scroll of the page) ends the editing.
  Offset? _outsideDown;

  CalendarEvent? get _event => widget.editing;

  @override
  void initState() {
    super.initState();
    final e = _event;
    _loadCalendars();
    if (e != null && !e.isAllDay) {
      _start = TimeOfDay.fromDateTime(e.start);
      _end = TimeOfDay.fromDateTime(e.end);
    }
    _title.addListener(() => setState(() {}));
    _focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    setState(() {});
    if (_event == null || _focus.hasFocus || _busy || _saving) return;
    // Tapped elsewhere: editing ends, unchanged. Checked a frame later, as
    // focus may just be moving to one of the line's own buttons.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_focus.hasFocus && !_busy && !_saving) widget.onClose?.call();
    });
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
        // Read-only calendars (e.g. contact birthdays) are listed too, greyed
        // out, so the picker is visible and explains why they can't be chosen.
        _calendars = all;
        _calendarId = _event != null
            ? _event!.calendarId
            : writable.any((c) => c.id == saved) ? saved : null;
      });
    } catch (e) {
      if (_event != null) return; // Nothing to choose: it stays where it is.
      // No list to choose from: the default is used, and she is told so.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr(
                'Your calendars could not be loaded, so the new event goes to the default calendar: {error}',
                {'error': e}))));
      }
    }
  }

  CalendarInfo? get _chosen {
    for (final c in _calendars) {
      if (c.id == _calendarId) return c;
    }
    return null;
  }

  bool get _canSave => _title.text.trim().isNotEmpty && !_saving;

  /// Runs a picker or sheet without that ending the editing, then puts the
  /// cursor back.
  Future<T> _aside<T>(Future<T> Function() open) async {
    _busy = true;
    try {
      return await open();
    } finally {
      _busy = false;
      if (mounted && _event != null) _focus.requestFocus();
    }
  }

  /// Asks before an existing event is moved to [to].
  Future<bool> _confirmMove(CalendarInfo to) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => _moveDialog(to.name),
      ) ??
      false;

  /// The time of this repeating event can't be changed in its calendar.
  void _explainLocked() {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            tr("Changing the time of a repeating event isn't supported here."))));
  }

  void _explainNoMove() {
    final e = _event!;
    final why = e.recurring
        ? "A repeating event can't be moved to another calendar here."
        : "There is no other calendar this event can be moved to.";
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr(why))));
  }

  Future<void> _pickTimes() async {
    final e = _event;
    if (e != null && _multiDay(e)) return _details();
    await _aside(() async {
      final start = await showTimePicker(
        context: context,
        initialTime: _start ?? const TimeOfDay(hour: 9, minute: 0),
        helpText: tr('START TIME'),
      );
      if (start == null || !mounted) return;
      // The end offered keeps the event as long as it was (an hour for a
      // new one), as moving the start in the details does.
      final s0 = _start, e0 = _end;
      var length = s0 == null || e0 == null
          ? 0
          : ((e0.hour * 60 + e0.minute) - (s0.hour * 60 + s0.minute)) % (24 * 60);
      if (length == 0) length = 60;
      final endMinutes = (start.hour * 60 + start.minute + length) % (24 * 60);
      final end = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: endMinutes ~/ 60, minute: endMinutes % 60),
        helpText: tr('END TIME'),
      );
      if (end == null || !mounted) return;
      setState(() {
        _start = start;
        _end = end;
      });
    });
  }

  /// The times on the line, on the event's (or the line's) day.
  (DateTime, DateTime, bool) _times() {
    final d = _event?.start ?? widget.date;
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
    return (start, end, allDay);
  }

  /// The event as the line shows it now.
  CalendarEvent _draft() {
    final e = _event;
    final title = _title.text.trim();
    if (e != null && _multiDay(e)) return e.copyWith(title: title);
    final (start, end, allDay) = _times();
    return (e ??
            CalendarEvent(
                id: '',
                calendarId: _calendarId ?? '',
                title: '',
                start: start,
                end: end))
        .copyWith(
            title: title,
            start: start,
            end: end,
            isAllDay: allDay);
  }

  /// The line's changes to the event being edited: its title and time.
  EventEdit _edit() {
    final o = _event!;
    final d = _draft();
    final timeChanged =
        d.start != o.start || d.end != o.end || d.isAllDay != o.isAllDay;
    return EventEdit.save(
      title: d.title,
      start: timeChanged ? d.start : null,
      end: timeChanged ? d.end : null,
      isAllDay: timeChanged ? d.isAllDay : null,
      calendarId: _calendarId == o.calendarId ? null : _calendarId,
    );
  }

  /// Whether the event being edited can be moved to another calendar: not a
  /// repeating one (the series would stay behind), nor one from a calendar
  /// that can't be written to.
  bool get _canMove {
    final e = _event;
    if (e == null || e.recurring) return false;
    return _calendars.any((c) => c.id == e.calendarId && !c.readOnly) &&
        _calendars.where((c) => !c.readOnly).length > 1;
  }

  /// Everything else about the event, in the details sheet.
  Future<void> _details() async {
    final e = _event;
    final result = await _aside(() => _eventDetailsSheet(context,
        original: e, draft: _draft()));
    if (result == null || !mounted) return;
    if (e == null) {
      await _create(result);
    } else {
      await _apply(result);
    }
  }

  Future<void> _submit() async {
    if (!_canSave) return;
    if (_event != null) return _apply(_edit());
    final (start, end, allDay) = _times();
    await _create(EventEdit.save(
        title: _title.text.trim(),
        start: start,
        end: end,
        isAllDay: allDay,
        calendarId: _calendarId));
  }

  Future<void> _create(EventEdit x) async {
    setState(() => _saving = true);
    try {
      await widget.onCreate(
        title: x.title!,
        start: x.start!,
        end: x.end!,
        isAllDay: x.isAllDay!,
        attendees: x.attendees ?? const [],
        calendarId: x.calendarId,
        description: x.description,
        location: x.location,
        extras: x.extras ?? const EventExtras(),
      );
      if (!mounted) return;
      setState(() {
        _title.clear();
        _start = _end = null;
      });
    } catch (err) {
      if (mounted) {
        // Everything she typed is kept in [x]: trying again sends it all.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Could not add event: {error}', {'error': err})),
          duration: const Duration(seconds: 10),
          action: SnackBarAction(label: tr('Try again'), onPressed: () => _create(x)),
        ));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _apply(EventEdit x) async {
    setState(() => _saving = true);
    var saved = false;
    try {
      await widget.onSave!(x);
      saved = true;
    } catch (err) {
      // Kept as it is, with every field, so she can try again.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Could not change event: {error}', {'error': err})),
          duration: const Duration(seconds: 10),
          // After a half-done move the same edit would make a third copy.
          action: err is MoveIncompleteException
              ? null
              : SnackBarAction(label: tr('Try again'), onPressed: () => _apply(x)),
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        if (saved) widget.onClose?.call();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = _event != null;
    final timed = _start != null && _end != null;
    final active = editing || _focus.hasFocus || _title.text.isNotEmpty;
    final multi = editing && _multiDay(_event!);
    final locked = editing && !_event!.canChangeOccurrence;
    final line = _LineScope.of(context);
    return SizedBox(
      height: line,
      child: Row(
        children: [
          // The calendar's chip: where it sits on the event's line, and the
          // calendar picker when there is a choice. On desktop/web a click
          // outside the field unfocuses it, which would hide the buttons
          // before the click lands; TextFieldTapRegion counts clicks on them
          // as "inside" the field.
          if (editing ? _canMove : _calendars.length > 1)
            TextFieldTapRegion(
              child: PopupMenuButton<String>(
                tooltip: tr('Calendar: {name}', {'name': _chosen?.name ?? tr('default')}),
                padding: EdgeInsets.zero,
                color: _paperColor,
                // Choosing from the menu takes the focus off the field, which
                // must not end the editing.
                onOpened: () => _busy = true,
                onCanceled: () {
                  _busy = false;
                  if (editing) _focus.requestFocus();
                },
                onSelected: (id) async {
                  if (editing && id != _calendarId) {
                    final c = _calendars.firstWhere((c) => c.id == id);
                    final ok = await _confirmMove(c);
                    if (!mounted) return;
                    if (!ok) {
                      _busy = false;
                      _focus.requestFocus();
                      return;
                    }
                  }
                  _busy = false;
                  setState(() => _calendarId = id);
                  if (editing) {
                    _focus.requestFocus();
                  } else {
                    CalendarService.instance.setDefaultCalendarId(id);
                  }
                },
                itemBuilder: (_) => [
                  for (final c in _calendars)
                    CheckedPopupMenuItem<String>(
                      value: c.id,
                      enabled: !c.readOnly,
                      checked: c.id == _calendarId,
                      child: Row(children: [
                        _CalendarChip(c.color),
                        Flexible(
                          child: Text(
                              (c.accountName == null ? c.name : '${c.name} · ${c.accountName}') +
                                  (c.readOnly ? ' (${tr('read-only')})' : ''),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.readOnly ? _mutedColor : _inkColor)),
                        ),
                      ]),
                    ),
                ],
                // A thumb needs more than the 20px slot: on a phone the tap
                // area reaches 44 wide, taken from the time slot beside it.
                child: SizedBox(
                  width: _ChipSlot.width(context) + _chipTapExtra(context),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _ChipSlot(_chosen?.color, outline: true),
                  ),
                ),
              ),
            )
          else if (editing)
            // Not movable: a tap says why. Without this it fell through to
            // the page, which ended the editing.
            TextFieldTapRegion(
              child: InkWell(
                onTap: _explainNoMove,
                child: SizedBox(
                  width: _ChipSlot.width(context) + _chipTapExtra(context),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _ChipSlot(
                        CalendarService.instance.calendarColor(_event!.calendarId)),
                  ),
                ),
              ),
            )
          else
            _ChipSlot(_chosen?.color),
          TextFieldTapRegion(
            child: InkWell(
              onTap: locked ? _explainLocked : _pickTimes,
              onLongPress: timed && !multi && !locked
                  ? () => setState(() => _start = _end = null)
                  : null,
              child: SizedBox(
                width: (editing ? 52 + 36 : 92) -
                    _ChipSlot.width(context) -
                    ((editing || _calendars.length > 1) ? _chipTapExtra(context) : 0),
                // The time is scaled to fit this slot; the right padding
                // keeps a gap before the title, which otherwise touches it.
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                  multi
                      ? tr('Several days')
                      : timed
                          ? '${_hm(_start!)}–${_hm(_end!)}'
                          : (active ? tr('All day') : tr('+ time')),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                      fontSize: 12,
                      color: timed || multi ? _inkColor : _mutedColor,
                      decoration: TextDecoration.underline,
                      decorationColor: _ruleColor),
                ),
                ),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: TextField(
              controller: _title,
              focusNode: _focus,
              autofocus: editing,
              enabled: !_saving,
              onTapOutside: editing ? (e) => _outsideDown = e.position : null,
              onTapUpOutside: editing
                  ? (e) {
                      final down = _outsideDown;
                      _outsideDown = null;
                      if (down != null && (e.position - down).distance < kTouchSlop) {
                        _focus.unfocus();
                      }
                    }
                  : null,
              onSubmitted: (_) => _submit(),
              textInputAction: TextInputAction.done,
              cursorColor: _accentColor,
              // As tall as the letters, not the whole ruled line.
              cursorHeight: _caretHeight(context, 14, line),
              strutStyle: _lineStrut(context, line),
              style: TextStyle(fontSize: 14, color: _inkColor, height: _lineFactor(context, line, 14)),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: tr(editing ? 'Title' : 'New event…'),
                hintStyle:
                    TextStyle(fontSize: 14, color: _mutedColor, height: _lineFactor(context, line, 14)),
              ),
            ),
          ),
          // Editing keeps showing who the event is with, as on the line.
          if (editing && eventPeople(_event!).isNotEmpty)
            Expanded(
              flex: 2,
              child: Text(
                '  ${eventPeople(_event!).map((p) => p.name ?? p.email).join(', ')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                strutStyle: _lineStrut(context, line),
                style: TextStyle(fontSize: 12, color: _mutedColor),
              ),
            ),
          if (active)
            TextFieldTapRegion(
              child: _MiniButton(
                icon: Icons.tune,
                tooltip: tr('More details'),
                onTap: _saving ? null : _details,
              ),
            ),
          if (_title.text.trim().isNotEmpty)
            TextFieldTapRegion(
              child: _MiniButton(
                  icon: Icons.check,
                  tooltip: tr(editing ? 'Save' : 'Add event'),
                  onTap: _canSave ? _submit : null),
            ),
        ],
      ),
    );
  }
}

/// Width of the small buttons next to an event: wider on a phone, where the
/// line can't grow taller but a thumb needs about 44 to land on it.
double _buttonWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 600 ? 44 : 30;

/// Extra width given to the calendar chip's tap area on a phone.
double _chipTapExtra(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 600 ? 24 : 0;

class _MiniButton extends StatelessWidget {
  const _MiniButton({required this.icon, required this.tooltip, this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: _buttonWidth(context),
          height: _LineScope.of(context),
          child: Icon(icon, size: 18, color: onTap == null ? _mutedColor : _inkColor),
        ),
      ),
    );
  }
}

/// Opens the people picker for [e] (from the names on its line) and saves
/// the new guest list through [save], without the details sheet.
Future<void> _editPeopleOf(BuildContext context, CalendarEvent e,
    Future<void> Function(EventEdit edit) save) async {
  final service = CalendarService.instance;
  final invites = service.canWriteAttendees ? service.sendInvites() : null;
  final picked = await _pickPeopleSheet(context, eventPeople(e));
  if (picked == null) return;
  final canInvite = invites != null && await invites;
  final x = _peopleEdit(
      e, picked, descriptionWithoutPeople(e.description), canInvite);
  if (x.description == null && x.attendees == null) return;
  await save(EventEdit.save(
      title: e.title, description: x.description, attendees: x.attendees));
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
  // Contacts without an email: added by name only, noted in the description.
  List<Attendee> _noEmail = [];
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

  /// Device contacts plus those of the connected Google / CalDAV accounts.
  /// Each source is skipped silently when unavailable or refused.
  Future<void> _loadContacts() async {
    final entries = <({String? name, List<String> emails})>[];
    if (contactsSupported) {
      try {
        final status = await contacts.FlutterContacts.permissions
            .request(contacts.PermissionType.read);
        if (status == contacts.PermissionStatus.granted ||
            status == contacts.PermissionStatus.limited) {
          for (final c in await loadEnabledContacts()) {
            entries.add((
              name: c.displayName,
              emails: [for (final e in c.emails) e.address],
            ));
          }
        } else if (mounted) {
          setState(() => _contactsDenied = true);
        }
      } catch (e) {
        debugPrint('Could not load contacts: $e');
      }
      _showContacts(entries);
    }
    try {
      entries.addAll(await loadRemoteContacts());
    } catch (e) {
      debugPrint('Could not load account contacts: $e');
    }
    _showContacts(entries);
  }

  void _showContacts(List<({String? name, List<String> emails})> entries) {
    final seen = <String>{};
    final people = <Attendee>[
      for (final c in entries)
        for (final e in c.emails)
          if (seen.add(e.toLowerCase())) Attendee(email: e, name: c.name),
    ]..sort((a, b) => (a.name ?? a.email)
        .toLowerCase()
        .compareTo((b.name ?? b.email).toLowerCase()));
    final named = <String>{for (final p in people) (p.name ?? '').toLowerCase()};
    final noEmail = <Attendee>{
      for (final c in entries)
        if (c.emails.isEmpty &&
            c.name != null &&
            c.name!.isNotEmpty &&
            !named.contains(c.name!.toLowerCase()))
          Attendee(email: '', name: c.name),
    }.toList()
      ..sort((a, b) => a.name!.toLowerCase().compareTo(b.name!.toLowerCase()));
    if (mounted) {
      setState(() {
        _contacts = people;
        _noEmail = noEmail;
      });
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
      if (m == null && !text.contains('@')) {
        // A plain name: no email, only noted in the event.
        a = Attendee(email: '', name: text);
      } else if (!_emailRe.hasMatch(email)) {
        setState(() => _error = tr('Enter an email address'));
        return;
      } else {
        a = Attendee(email: email, name: name == null || name.isEmpty ? null : name);
      }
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
        for (final p in _people)
          if (!p.isNameOnly) p.email,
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
    final noEmail = searching
        ? _noEmail
            .where((n) =>
                !_people.contains(n) && n.name!.toLowerCase().contains(query))
            .take(3)
            .toList()
        : const <Attendee>[];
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
              keyboardType: TextInputType.text,
              onSubmitted: (_) => _add(),
              decoration: InputDecoration(
                hintText: tr('Search contacts, or enter a name or email'),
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
                      onPressed: () async {
                        final ok = await openContactCard(
                            name: p.name, email: p.email);
                        if (!ok && mounted) {
                          ScaffoldMessenger.maybeOf(this.context)?.showSnackBar(
                              SnackBar(content: Text(tr('No contact found'))));
                        }
                      },
                      onDeleted: () => setState(() => _people.remove(p)),
                    ),
                ],
              ),
            ],
            if (suggestions.isNotEmpty || noEmail.isNotEmpty) ...[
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
                  ),
              for (final n in noEmail)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(n.name!),
                  subtitle: Text(tr('No email address')),
                  onTap: () => _add(n),
                ),
              if (!searching)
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


AlertDialog _moveDialog(String name) => AlertDialog(
      title: Text(tr('Move to {name}?', {'name': name})),
      content: Text(tr(
          'The event is copied there and removed here. Anything this app does not show, such as attachments or video-call links, is not carried over.')),
      actions: [
        Builder(
            builder: (c) => TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(tr('Cancel')))),
        Builder(
            builder: (c) => FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(tr('Move')))),
      ],
    );

// --- Details -----------------------------------------------------------------

/// What the details sheet or an edited line asks for. For a new event every
/// field is given; for an existing one null means "unchanged".
class EventEdit {
  const EventEdit.delete()
      : delete = true,
        title = null,
        start = null,
        end = null,
        isAllDay = null,
        description = null,
        location = null,
        attendees = null,
        extras = null,
        calendarId = null;
  const EventEdit.save({
    required String this.title,
    this.start,
    this.end,
    this.isAllDay,
    this.description,
    this.location,
    this.attendees,
    this.extras,
    this.calendarId,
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

  /// Only the fields that were changed.
  final EventExtras? extras;

  /// New events: the calendar to write to (null = the default).
  final String? calendarId;
}

/// Reminder choices offered, before the start.
const _reminderChoices = [
  Duration.zero,
  Duration(minutes: 5),
  Duration(minutes: 10),
  Duration(minutes: 15),
  Duration(minutes: 30),
  Duration(hours: 1),
  Duration(hours: 2),
  Duration(days: 1),
  Duration(days: 2),
  Duration(days: 7),
];

String _reminderLabel(Duration d) {
  final m = d.inMinutes;
  if (m == 0) return tr('At the start');
  if (m % (7 * 24 * 60) == 0) {
    final n = m ~/ (7 * 24 * 60);
    return tr(n == 1 ? '1 week before' : '{n} weeks before', {'n': n});
  }
  if (m % (24 * 60) == 0) {
    final n = m ~/ (24 * 60);
    return tr(n == 1 ? '1 day before' : '{n} days before', {'n': n});
  }
  if (m % 60 == 0) {
    final n = m ~/ 60;
    return tr(n == 1 ? '1 hour before' : '{n} hours before', {'n': n});
  }
  return tr('{n} min before', {'n': m});
}

String _repeatLabel(Repeat r) => switch (r) {
      Repeat.daily => tr('Every day'),
      Repeat.weekly => tr('Every week'),
      Repeat.monthly => tr('Every month'),
      Repeat.yearly => tr('Every year'),
    };

/// Every detail of an event: [original] to change it (null for a new one),
/// starting from [draft] (what its line shows, which may already differ).
Future<EventEdit?> _eventDetailsSheet(BuildContext context,
    {CalendarEvent? original, required CalendarEvent draft}) async {
  _detailsOpen.value++;
  try {
    return await showModalBottomSheet<EventEdit>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _paperColor,
      showDragHandle: true,
      builder: (_) => _EventDetailsSheet(original: original, draft: draft),
    );
  } finally {
    _detailsOpen.value--;
  }
}

/// How many details sheets are open (a tapped reminder waits for them).
final _detailsOpen = ValueNotifier<int>(0);

class _EventDetailsSheet extends StatefulWidget {
  const _EventDetailsSheet({this.original, required this.draft});
  final CalendarEvent? original;
  final CalendarEvent draft;

  @override
  State<_EventDetailsSheet> createState() => _EventDetailsSheetState();
}

class _EventDetailsSheetState extends State<_EventDetailsSheet> {
  CalendarEvent get _d => widget.draft;
  bool get _creating => widget.original == null;

  late final _title = TextEditingController(text: _d.title);
  late final _location = TextEditingController(text: _d.location);
  late final _notes =
      TextEditingController(text: descriptionWithoutPeople(_d.description));
  late final _url = TextEditingController(text: _d.extras.url);
  late List<Attendee> _people = _creating ? [..._d.attendees] : eventPeople(_d);
  bool _canInvite = false;

  late bool _allDay = _d.isAllDay;
  late DateTime _start = _d.start;
  // For all-day events the stored end is the midnight after the last day;
  // edit the last day itself.
  late DateTime _end = _d.isAllDay
      ? DateTime(_d.end.year, _d.end.month, _d.end.day - 1)
      : _d.end;

  // The extras, and which of them were touched: only those are saved, so
  // ones that could not be loaded are never overwritten.
  late List<Duration>? _reminders = _d.extras.reminders;
  late String? _repeat = _d.extras.repeat;
  late bool _busy = _d.extras.busy ?? true;
  late bool _recurring = _d.recurring;
  late bool _canChangeRepeat = _d.canChangeRepeat;
  late bool _canChangeOccurrence = _d.canChangeOccurrence;
  late String _loadedUrl = _d.extras.url ?? '';
  bool _touchedReminders = false, _touchedRepeat = false, _touchedBusy = false;
  bool _loading = false;

  List<CalendarInfo> _calendars = const [];
  late String? _calendarId = _d.calendarId.isEmpty ? null : _d.calendarId;
  bool _confirmDelete = false;

  @override
  void initState() {
    super.initState();
    final service = CalendarService.instance;
    if (service.canWriteAttendees) {
      service.sendInvites().then((v) {
        if (mounted) setState(() => _canInvite = v);
      });
    }
    service.listCalendars().then((all) {
      if (mounted) setState(() => _calendars = all);
    }, onError: (_) {});
    if (!_creating) _loadDetails();
  }

  /// Whether the reminders and repeat rule could not be loaded: they are
  /// then neither shown (as if there were none) nor saved.
  bool _detailsFailed = false;

  void _loadDetails() {
    setState(() {
      _loading = true;
      _detailsFailed = false;
    });
    CalendarService.instance.loadDetails(widget.original!).then((full) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        final x = full.extras;
        if (!_touchedReminders) _reminders = x.reminders;
        if (!_touchedRepeat) _repeat = x.repeat;
        if (!_touchedBusy) _busy = x.busy ?? true;
        if (_url.text == _loadedUrl) _url.text = x.url ?? '';
        _loadedUrl = x.url ?? '';
        _recurring = full.recurring;
        _canChangeRepeat = full.canChangeRepeat;
        _canChangeOccurrence = full.canChangeOccurrence;
      });
    }, onError: (Object e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _detailsFailed = true;
        });
      }
    });
  }

  Widget _detailsFailedNote() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(Icons.error_outline, size: 18, color: _mutedColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                tr("The reminders and repeat of this event could not be loaded. They stay as they are."),
                style: TextStyle(fontSize: 12, color: _mutedColor)),
          ),
          TextButton(onPressed: _loadDetails, child: Text(tr('Try again'))),
        ]),
      );

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _openContact(Attendee p) async {
    if (await openContactFor(p) || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('No contact found for {name}',
            {'name': p.name ?? p.email}))));
  }

  Future<void> _pickPeople() async {
    final picked = await _pickPeopleSheet(context, _people);
    if (picked != null && mounted) setState(() => _people = picked);
  }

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

  Future<void> _openUrl() async {
    var u = _url.text.trim();
    if (!u.contains('://')) u = 'https://$u';
    final uri = Uri.tryParse(u);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr("Couldn't open the link."))));
      }
    }
  }

  /// The calendar can't move just this occurrence of a repeating event; it
  /// can once the event no longer repeats.
  bool get _timeLocked =>
      !_canChangeOccurrence && !(_touchedRepeat && _repeat == null);

  /// The end picked lies before the start; saving waits until it is fixed
  /// rather than guess which of the two was meant.
  bool get _endsBeforeStart => _allDay
      ? DateTime(_end.year, _end.month, _end.day)
          .isBefore(DateTime(_start.year, _start.month, _start.day))
      : _end.isBefore(_start);

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty || _endsBeforeStart) return;
    DateTime start, end;
    if (_allDay) {
      start = DateTime(_start.year, _start.month, _start.day);
      end = DateTime(_end.year, _end.month, _end.day + 1);
    } else {
      start = _start;
      end = _end;
    }
    final url = _url.text.trim();
    final notes = _notes.text.trim();
    final location = _location.text.trim();
    final o = widget.original;
    if (o == null) {
      // A new event: everything as it is. Guests are noted by the calendar
      // service where they can't be invited.
      Navigator.pop(
          context,
          EventEdit.save(
            title: title,
            start: start,
            end: end,
            isAllDay: _allDay,
            description: notes.isEmpty ? null : notes,
            location: location.isEmpty ? null : location,
            attendees: _people,
            calendarId: _calendarId,
            extras: EventExtras(
              reminders: _touchedReminders ? _reminders : null,
              repeat: _repeat == null || _repeat!.isEmpty ? null : _repeat,
              busy: _busy ? null : false,
              url: url.isEmpty ? null : url,
            ),
          ));
      return;
    }
    final timeChanged = start != o.start || end != o.end || _allDay != o.isAllDay;
    final people = _peopleEdit(o, _people, notes, _canInvite);
    final extras = EventExtras(
      reminders: _touchedReminders ? _reminders ?? const [] : null,
      repeat: _touchedRepeat ? _repeat ?? '' : null,
      busy: _touchedBusy ? _busy : null,
      url: url == _loadedUrl ? null : url,
    );
    Navigator.pop(
        context,
        EventEdit.save(
          title: title,
          start: timeChanged ? start : null,
          end: timeChanged ? end : null,
          isAllDay: timeChanged ? _allDay : null,
          location: location == (o.location ?? '') ? null : location,
          description: people.description,
          attendees: people.attendees,
          extras: extras.isEmpty ? null : extras,
          calendarId: _calendarId == o.calendarId ? null : _calendarId,
        ));
  }

  Widget _row(String label, DateTime v, bool start) {
    // The end shows in red while it is before the start.
    final wrong = !start && _endsBeforeStart
        ? TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error)
        : null;
    return Padding(
        padding: EdgeInsets.zero,
        child: Row(children: [
          SizedBox(
              height: 44,
              width: 80,
              child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(label,
                      style: TextStyle(fontSize: 12, color: _mutedColor)))),
          TextButton(
              style: wrong,
              onPressed: _timeLocked ? null : () => _pickDate(start),
              child: Text(shortDate(v))),
          if (!_allDay) ...[
            const SizedBox(width: 12),
            TextButton(
                style: wrong,
                onPressed: _timeLocked ? null : () => _pickTime(start),
                child: Text(_hm(TimeOfDay(hour: v.hour, minute: v.minute)))),
          ],
        ]),
      );
  }

  /// A label in the left column, as for the start and end.
  Widget _labelled(String label, Widget child) => Padding(
        padding: EdgeInsets.zero,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            SizedBox(
                width: 80,
                child: Text(label, style: TextStyle(fontSize: 12, color: _mutedColor))),
            Expanded(child: child),
          ]),
        ),
      );

  Widget _reminderRow() {
    final list = _reminders;
    return _labelled(
      tr('Reminders'),
      Wrap(spacing: 6, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (list == null)
          Text(tr("Calendar's default"), style: TextStyle(fontSize: 13, color: _mutedColor))
        else if (list.isEmpty)
          Text(tr('None'), style: TextStyle(fontSize: 13, color: _mutedColor)),
        for (final d in list ?? const <Duration>[])
          InputChip(
            label: Text(_reminderLabel(d), style: const TextStyle(fontSize: 12)),
            backgroundColor: _paperColor,
            visualDensity: VisualDensity.compact,
            onDeleted: () => setState(() {
              _touchedReminders = true;
              _reminders = [...list!]..remove(d);
            }),
          ),
        PopupMenuButton<Duration>(
          tooltip: tr('Add a reminder'),
          color: _paperColor,
          icon: const Icon(Icons.add_alarm_outlined, size: 20),
          onSelected: (d) => setState(() {
            _touchedReminders = true;
            _reminders = {...?list, d}.toList()..sort();
          }),
          itemBuilder: (_) => [
            for (final d in _reminderChoices)
              if (!(list ?? const []).contains(d))
                PopupMenuItem(value: d, child: Text(_reminderLabel(d))),
          ],
        ),
      ]),
    );
  }

  Widget _repeatRow() {
    // '' = once; '?' = repeats, but how is not known yet.
    final rule = _repeat ?? (_recurring ? '?' : '');
    final plain = rule.isEmpty || rule == '?' ? null : Repeat.of(rule);
    final custom = rule.isNotEmpty && plain == null;
    final editable = _creating || _canChangeRepeat;
    return _labelled(
      tr('Repeat'),
      Row(children: [
        Expanded(
          child: DropdownButton<String>(
            value: plain?.rule ?? rule,
            isExpanded: true,
            isDense: true,
            underline: const SizedBox.shrink(),
            dropdownColor: _paperColor,
            style: TextStyle(fontSize: 14, color: _inkColor),
            onChanged: editable
                ? (v) => setState(() {
                      _touchedRepeat = true;
                      _repeat = v == null || v.isEmpty ? null : v;
                    })
                : null,
            items: [
              DropdownMenuItem(value: '', child: Text(tr('Does not repeat'))),
              for (final r in Repeat.values)
                DropdownMenuItem(value: r.rule, child: Text(_repeatLabel(r))),
              if (custom)
                DropdownMenuItem(
                    value: rule,
                    enabled: false,
                    child: Text(rule == '?' ? tr('Repeats') : tr('Custom repeat'))),
            ],
          ),
        ),
        if (!editable)
          Tooltip(
            message: tr("This calendar can't change how an existing event repeats."),
            child: Icon(Icons.info_outline, size: 16, color: _mutedColor),
          ),
      ]),
    );
  }

  /// A line saying what this calendar can't do, under what it concerns.
  Widget _limit(String text) => Padding(
        padding: const EdgeInsets.only(left: 80, bottom: 4),
        child: Row(children: [
          Icon(Icons.info_outline, size: 14, color: _mutedColor),
          const SizedBox(width: 6),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 12, color: _mutedColor))),
        ]),
      );

  /// Removing the event, at the top of the sheet where it is easy to find
  /// (and not under the keyboard); it asks once more before it goes.
  List<Widget> _removeButtons(BuildContext context) {
    final red = Theme.of(context).colorScheme.error;
    if (!_canChangeOccurrence) {
      // Shown, so it is clear why it can't be used.
      return [
        Tooltip(
          triggerMode: TooltipTriggerMode.tap,
          message: tr(
              "Deleting a repeating event isn't supported here; it would remove every occurrence."),
          child: TextButton.icon(
            onPressed: null,
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(tr('Delete')),
          ),
        ),
      ];
    }
    if (!_confirmDelete) {
      return [
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: red),
          onPressed: () => setState(() => _confirmDelete = true),
          icon: const Icon(Icons.delete_outline, size: 18),
          label: Text(tr('Delete')),
        ),
      ];
    }
    return [
      TextButton(
          onPressed: () => setState(() => _confirmDelete = false),
          child: Text(tr('Keep'))),
      FilledButton(
        style: FilledButton.styleFrom(
            backgroundColor: red,
            foregroundColor: Theme.of(context).colorScheme.onError),
        onPressed: () => Navigator.pop(context, const EventEdit.delete()),
        child: Text(tr('Really delete')),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final writable = _calendars.where((c) => !c.readOnly).toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(tr(_creating ? 'New event' : 'Event details'),
                      style: TextStyle(fontSize: 16, color: _inkColor)),
                ),
                if (!_creating) ..._removeButtons(context),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: _title,
                decoration:
                    InputDecoration(hintText: tr('Title'), isDense: true),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('All day')),
                value: _allDay,
                onChanged: _timeLocked
                    ? null
                    : (v) => setState(() {
                          if (_allDay && !v) {
                            // Off: a timed event, not one from 00:00 to 00:00.
                            final h = _start.hour == 0 && _start.minute == 0
                                ? 9
                                : _start.hour;
                            _start = DateTime(_start.year, _start.month,
                                _start.day, h, _start.minute);
                            _end = DateTime(_end.year, _end.month, _end.day, h,
                                    _start.minute)
                                .add(const Duration(hours: 1));
                          }
                          _allDay = v;
                        }),
              ),
              _row(tr('Starts'), _start, true),
              _row(tr('Ends'), _end, false),
              if (_timeLocked)
                _limit(tr("Changing the time of a repeating event isn't supported here.")),
              if (_endsBeforeStart)
                Padding(
                  padding: const EdgeInsets.only(left: 80, bottom: 4),
                  child: Text(tr('Ends before it starts'),
                      style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.error)),
                ),
              const Divider(height: 28),
              // A repeating event stays where it is: moving one occurrence
              // can't take the series with it.
              if ((_creating || (!_recurring && writable.any((c) => c.id == _d.calendarId))) &&
                  writable.length > 1)
                _labelled(
                  tr('Calendar'),
                  DropdownButton<String?>(
                    value: writable.any((c) => c.id == _calendarId) ? _calendarId : null,
                    isExpanded: true,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    dropdownColor: _paperColor,
                    style: TextStyle(fontSize: 14, color: _inkColor),
                    onChanged: (v) async {
                      if (!_creating && v != null && v != _calendarId) {
                        final ok = await showDialog<bool>(
                            context: context,
                            builder: (_) => _moveDialog(
                                writable.firstWhere((c) => c.id == v).name));
                        if (ok != true || !mounted) return;
                      }
                      setState(() => _calendarId = v);
                    },
                    items: [
                      if (_creating)
                        DropdownMenuItem(value: null, child: Text(tr('default'))),
                      for (final c in writable)
                        DropdownMenuItem(
                            value: c.id,
                            child: Row(children: [
                              _CalendarChip(c.color),
                              Flexible(
                                child: Text(
                                    c.accountName == null ? c.name : '${c.name} · ${c.accountName}',
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ])),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              TextField(
                controller: _location,
                decoration: InputDecoration(
                    hintText: tr('Location'),
                    isDense: true,
                    prefixIcon: Icon(Icons.place_outlined, size: 18)),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notes,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                    hintText: tr('Notes'),
                    isDense: true,
                    prefixIcon: Icon(Icons.notes, size: 18)),
              ),
              const SizedBox(height: 10),
              ValueListenableBuilder(
                valueListenable: _url,
                builder: (context, v, _) => TextField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    hintText: tr('Link'),
                    isDense: true,
                    prefixIcon: Icon(Icons.link, size: 18),
                    suffixIcon: v.text.trim().isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('Open link'),
                            icon: const Icon(Icons.open_in_new, size: 18),
                            onPressed: _openUrl,
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: EdgeInsets.zero,
                child: Row(children: [
                  Expanded(
                    child: Wrap(spacing: 8, runSpacing: 4, children: [
                      for (final p in _people)
                        InputChip(
                          label: Text(p.name ?? p.email),
                          backgroundColor: _paperColor,
                          onPressed: _creating ? null : () => _openContact(p),
                          onDeleted: () => setState(() => _people.remove(p)),
                        ),
                      if (_people.isEmpty)
                        Text(tr(_canInvite ? 'No guests' : 'No people'),
                            style: TextStyle(fontSize: 12, color: _mutedColor)),
                    ]),
                  ),
                  IconButton(
                      tooltip: tr(_canInvite ? 'Guests' : 'People'),
                      icon: const Icon(Icons.person_add_alt_outlined),
                      onPressed: _pickPeople),
                ]),
              ),
              const Divider(height: 28),
              if (_loading) const LinearProgressIndicator(minHeight: 2),
              if (_detailsFailed && !_touchedReminders && !_touchedRepeat)
                _detailsFailedNote()
              else ...[
                _reminderRow(),
                _repeatRow(),
              ],
              _labelled(
                tr('Show as'),
                Align(
                  alignment: Alignment.centerLeft,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: [
                      ButtonSegment(value: true, label: Text(tr('Busy'))),
                      ButtonSegment(value: false, label: Text(tr('Free'))),
                    ],
                    selected: {_busy},
                    onSelectionChanged: (v) => setState(() {
                      _touchedBusy = true;
                      _busy = v.first;
                    }),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(children: [
                const Spacer(),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(tr('Cancel'))),
                TextButton(
                    onPressed: _endsBeforeStart ? null : _save,
                    child: Text(tr(_creating ? 'Add event' : 'Save'))),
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
