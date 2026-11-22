import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as contacts;
import 'package:shared_preferences/shared_preferences.dart';

import 'calendar/calendar_service.dart';
import 'calendar/offline_calendar.dart';
import 'l10n.dart';
import 'color_wheel.dart';
import 'effects_settings.dart';
import 'export/pdf_export.dart';
import 'ink_book.dart';
import 'notes_book.dart';
import 'page_themes.dart';
import 'paper_sounds.dart';
import 'photos.dart';
import 'settings_page.dart';
import 'package:pen_ink/pen_ink.dart';
import 'theme_settings.dart';
import 'zoom_gesture.dart';
import 'storage/planner_store.dart';
import 'sync/sync_engine.dart';

part 'event_composer.dart';
part 'paper_feel.dart';
part 'export_flow.dart';
part 'page_theme_ui.dart';
part 'notes_pages.dart';
part 'page_turn.dart';
part 'year_spread.dart';

Color get _deskColor => Palette.desk;
Color get _paperColor => Palette.paper;
Color get _inkColor => Palette.ink;
Color get _mutedColor => Palette.muted;
Color get _ruleColor => Palette.rule;
Color get _accentColor => Palette.ink;
const _lineHeight = 28.0;

/// Pastel palette for colouring individual days.
const _pastelPalette = <(String, Color)>[
  ('Blush', Color(0xFFF8C8D4)),
  ('Peach', Color(0xFFFFD8B8)),
  ('Butter', Color(0xFFFFF1B0)),
  ('Mint', Color(0xFFC8EBD2)),
  ('Sky', Color(0xFFC6E2F7)),
  ('Lavender', Color(0xFFDCD0F2)),
  ('Lilac', Color(0xFFEFCBEA)),
  ('Stone', Color(0xFFE3E0DA)),
];

/// Bottom sheet to choose a day's colour. Returns the chosen colour's ARGB
/// value, 0 to clear, or null if dismissed.
Future<int?> _pickDayColor(BuildContext context, DateTime date, int? current) {
  return showModalBottomSheet<int>(
    context: context,
    backgroundColor: _paperColor,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                '${dayNames[date.weekday - 1]}, ${monthDay(date)}',
                style: TextStyle(fontSize: 16, color: _inkColor)),
            const SizedBox(height: 16),
            Wrap(
              spacing: 14,
              runSpacing: 14,
              children: [
                for (final (name, color) in _pastelPalette)
                  Tooltip(
                    message: tr(name),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => Navigator.pop(ctx, color.toARGB32()),
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: current == color.toARGB32()
                                ? _inkColor
                                : _ruleColor,
                            width: current == color.toARGB32() ? 2 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (current != null) ...[
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 0),
                child: Text(tr('Clear colour')),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}


DateTime _mondayOf(DateTime d) =>
    DateTime(d.year, d.month, d.day - (d.weekday - DateTime.monday));

String _key(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

enum _ViewMode { week, month, year, notebook }

class WeekPlannerScreen extends StatefulWidget {
  const WeekPlannerScreen({super.key, required this.store, required this.notes, required this.dayColors});

  final PlannerStore store;
  final Notes notes;
  final Map<String, int> dayColors;

  @override
  State<WeekPlannerScreen> createState() => _WeekPlannerScreenState();
}

class _WeekPlannerScreenState extends State<WeekPlannerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  _ViewMode _mode = _ViewMode.week;
  late DateTime _monday = _mondayOf(DateTime.now());
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  final _calendar = CalendarService.instance;
  // Can change at runtime when a CalDAV account is added in settings.
  bool get _supported => _calendar.isAvailable;

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _hasAccess = false;
  Map<String, List<CalendarEvent>> _events = {};
  int _loadId = 0;

  late final AnimationController _turnCtl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 600));
  _Turn? _turning;
  // Size of the area the book is drawn in, measured while building.
  Size _bookArea = const Size(1000, 700);
  // The view the turn belongs to; zooming away from it drops the turn.
  _ViewMode _turnMode = _ViewMode.week;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadEvents(requestAccess: true);
    SyncEngine.instance.applied.addListener(_synced);
    CalendarOutbox.instance.sent.addListener(_outboxSent);
    SyncEngine.instance.syncNow();
  }

  /// Changes made offline reached the calendar (or were refused): show the
  /// calendar as it really is now, and say what didn't make it.
  void _outboxSent() {
    if (!mounted) return;
    _loadEvents();
    for (final f in CalendarOutbox.instance.takeFailures()) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(f)));
    }
  }

  /// Runs a calendar change and says so when it could only be saved on the
  /// device for now.
  Future<T> _queuedNote<T>(Future<T> Function() change) async {
    final before = CalendarOutbox.instance.queued.value;
    final r = await change();
    if (mounted && CalendarOutbox.instance.queued.value > before) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr("You're offline. The change is saved on this device "
              'and will be sent to the calendar when the connection is back.'))));
    }
    return r;
  }

  /// Another device's changes arrived: redraw notes and day colours.
  void _synced() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SyncEngine.instance.applied.removeListener(_synced);
    CalendarOutbox.instance.sent.removeListener(_outboxSent);
    _turnCtl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Pick up edits made in the system calendar app.
    if (state == AppLifecycleState.resumed) {
      _loadEvents();
      SyncEngine.instance.syncNow();
    }
    // Don't lose in-flight note edits if the app is killed in the background.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _notes.flush();
      InkBook.instance.flush();
      SyncEngine.instance.schedule();
    }
  }

  /// First day shown and number of days, for the current view.
  (DateTime, int) get _range => switch (_mode) {
        _ViewMode.week || _ViewMode.notebook => (_monday, 7),
        _ViewMode.month => (
          _month,
          DateTime(_month.year, _month.month + 1, 0).day
        ),
        _ViewMode.year => (
          DateTime(_month.year),
          DateTime(_month.year + 1).difference(DateTime(_month.year)).inDays
        ),
      };

  Future<void> _loadEvents({bool requestAccess = false}) async {
    if (!_supported) return;
    final id = ++_loadId;
    final (first, days) = _range;
    try {
      final granted = await _calendar.ensureAccess(prompt: requestAccess);
      final events = granted
          ? await _calendar.listEvents(
              first, DateTime(first.year, first.month, first.day + days))
          : const <CalendarEvent>[];
      if (!mounted || id != _loadId) return; // superseded by a newer load
      final problem = _calendar.lastError;
      if (problem != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Calendar problem: {error}', {'error': problem}))));
      }
      setState(() {
        _hasAccess = granted;
        _events = _groupByDay(first, days, events);
      });
    } catch (e) {
      debugPrint('Failed to load calendar events: $e');
    }
  }

  Map<String, List<CalendarEvent>> _groupByDay(
      DateTime first, int days, List<CalendarEvent> events) {
    final result = <String, List<CalendarEvent>>{};
    for (var i = 0; i < days; i++) {
      final start = DateTime(first.year, first.month, first.day + i);
      final end = DateTime(start.year, start.month, start.day + 1);
      final day = events
          .where((e) => e.start.isBefore(end) && e.end.isAfter(start) ||
              e.start == start && e.end == start)
          .toList()
        ..sort((a, b) {
          if (a.isAllDay != b.isAllDay) return a.isAllDay ? -1 : 1;
          return a.start.compareTo(b.start);
        });
      result[_key(start)] = day;
    }
    return result;
  }

  /// Notes, keyed by date ('yyyy-mm-dd'), 'notes-' + the week's Monday date,
  /// or 'month-' + the month's first day. Persisted via [PlannerStore].
  Notes get _notes => widget.notes;

  /// Day colours: date key -> ARGB value. Persisted via [PlannerStore].
  Map<String, int> get _dayColors => widget.dayColors;

  Future<void> _styleDay(DateTime date) async {
    final k = _key(date);
    final picked = await _pickDayColor(context, date, _dayColors[k]);
    if (picked == null || !mounted) return;
    setState(() {
      if (picked == 0) {
        _dayColors.remove(k);
      } else {
        _dayColors[k] = picked;
      }
    });
    widget.store.saveDayColor(k, picked == 0 ? null : picked);
    SyncEngine.instance.touch('color/$k');
  }

  /// Creates an event in the device calendar and refreshes the view.
  /// The event-creation UI will call this. Errors (no access, unsupported
  /// platform) propagate so the caller can show them.
  Future<void> addEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool isAllDay = false,
    String? description,
    String? location,
    List<Attendee> attendees = const [],
    String? calendarId,
  }) async {
    await _queuedNote(() => _calendar.createEvent(
          calendarId: calendarId,
          title: title,
          start: start,
          end: end,
          isAllDay: isAllDay,
          description: description,
          location: location,
          attendees: attendees,
        ));
    await _loadEvents();
  }

  /// A two-page spread, or the turning leaf while a page is being turned.
  Widget _spreadOrTurn((Widget, Widget) Function() pages,
      {Widget? phoneChild}) {
    if (_phone) return phoneChild ?? _yearSpread();
    final (left, right) = pages();
    if (_turning == null || _turnMode != _mode) {
      return _Book(left: left, right: right);
    }
    return _TurningBook(
      animation: _turnCtl,
      onReady: _startTurn,
      turn: _turning!,
      newLeft: left,
      newRight: right,
    );
  }

  void _openWeekOf(DateTime d) =>
      _setWeek(_mondayOf(d), half: d.weekday >= 5 ? 1 : 0);

  /// Year and month views: a day with events lists them (each editable); an empty day
  /// opens its week.
  Future<void> _yearDayTap(DateTime d) async {
    final events = _events[_key(d)] ?? const <CalendarEvent>[];
    if (events.isEmpty) return _openWeekOf(d);
    final picked = await _dayEventsSheet(context, d, events);
    if (!mounted) return;
    if (picked is CalendarEvent) {
      await _editEvent(picked);
    } else if (picked == true) {
      _openWeekOf(d);
    }
  }

  /// Opens the edit sheet for [event] and applies the result.
  Future<void> _editEvent(CalendarEvent event) async {
    final result = await _editEventSheet(context, event);
    if (result == null || !mounted) return;
    try {
      await _queuedNote(() => result.delete
          ? _calendar.deleteEvent(event)
          : _calendar.updateEvent(event,
              title: result.title,
              start: result.start,
              end: result.end,
              isAllDay: result.isAllDay,
              description: result.description,
              location: result.location,
              attendees: result.attendees));
      await _loadEvents();
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Could not change event: {error}', {'error': err}))));
      }
    }
  }

  Future<void> _openSettings() async {
    Navigator.of(context).pop(); // close the drawer
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
    // Calendar visibility may have changed.
    _loadEvents();
  }

  /// On phones only one page of the spread is shown at a time: 0 = Mon–Thu,
  /// 1 = Fri–Sun + notes.
  int _half = 0;

  bool get _phone => MediaQuery.sizeOf(context).width < 600;

  void _setWeek(DateTime monday, {int half = 0}) {
    setState(() {
      _mode = _ViewMode.week;
      _half = half;
      _monday = monday;
      _events = {};
    });
    _loadEvents();
  }

  void _setMonth(DateTime month) {
    setState(() {
      _mode = _ViewMode.month;
      _month = DateTime(month.year, month.month);
      _events = {};
    });
    _loadEvents();
  }

  void _setYear(int year) {
    setState(() {
      _mode = _ViewMode.year;
      _month = DateTime(year, _month.month);
      _events = {};
    });
    _loadEvents();
  }

  /// Pinch / Ctrl+scroll out: week -> month -> year.
  void _zoomOut() {
    switch (_mode) {
      case _ViewMode.week:
        _setMonth(DateTime(_monday.year, _monday.month, _monday.day + 3));
      case _ViewMode.month:
        _setYear(_month.year);
      case _ViewMode.year || _ViewMode.notebook:
        break;
    }
  }

  /// Pinch / Ctrl+scroll in: year -> month -> week.
  void _zoomIn() {
    switch (_mode) {
      case _ViewMode.year:
        _setMonth(_month);
      case _ViewMode.month:
        final now = DateTime.now();
        final inMonth = now.year == _month.year && now.month == _month.month;
        final day = inMonth ? now : _month;
        _setWeek(_mondayOf(day),
            half: _phone && inMonth && now.weekday >= 5 ? 1 : 0);
      case _ViewMode.week || _ViewMode.notebook:
        break;
    }
  }

  /// The two pages of the current spread, or null where there is only one
  /// (phones) and so nothing to turn.
  (Widget, Widget)? _currentPages() {
    if (_phone || _mode == _ViewMode.notebook) return null;
    switch (_mode) {
      case _ViewMode.week:
        final s = [for (var i = 0; i < 8; i++) _section(i)];
        return (
          _Page(sections: s.sublist(0, 4), notes: _notes),
          _Page(sections: s.sublist(4, 8), notes: _notes),
        );
      case _ViewMode.month:
        return _monthSpread().pages();
      case _ViewMode.year:
        return _yearSpread().pages();
      case _ViewMode.notebook:
        return null;
    }
  }

  _MonthSpread _monthSpread() => _MonthSpread(
        month: _month,
        events: _events,
        notes: _notes,
        dayColors: _dayColors,
        // Tapping a day lists its events (each editable, with an "open
        // week" option); long-press colours it.
        onDayTap: _yearDayTap,
        onDayStyle: _styleDay,
        onEventTap: _editEvent,
      );

  _YearSpread _yearSpread() => _YearSpread(
        year: _month.year,
        events: _events,
        dayColors: _dayColors,
        onDayTap: _yearDayTap,
        onMonthTap: _setMonth,
      );

  /// Runs [change] (which moves to another week, month or year), curling the
  /// page over when the effect is on and the screen shows two pages.
  void _turnWith(int dir, VoidCallback change) {
    if (_turning != null) return;
    PaperSounds.instance.pageTurn();
    final old =
        EffectsSettings.instance.pageTurn ? _currentPages() : null;
    if (old != null) {
      _turning = _Turn(dir, old.$1, old.$2);
      _turnMode = _mode;
    }
    change();
  }

  /// Moves to another week with a page-turn animation.
  void _flipTo(DateTime monday) {
    if (monday == _monday) return;
    _turnWith(monday.isAfter(_monday) ? 1 : -1, () => _setWeek(monday));
  }

  /// Runs the turn once the leaf has been photographed.
  void _startTurn() {
    _turnCtl.forward(from: 0).whenComplete(() {
      if (mounted) setState(() => _turning = null);
    });
  }

  final _notesKey = GlobalKey<NotesPagesViewState>();

  void _shift(int dir) => _mode == _ViewMode.notebook
      ? _notesKey.currentState?.shift(dir)
      : _mode == _ViewMode.week && _phone
      ? _shiftPage(dir)
      : _mode == _ViewMode.week
      ? _flipTo(DateTime(_monday.year, _monday.month, _monday.day + 7 * dir))
      : _mode == _ViewMode.month
      ? _turnWith(dir, () => _setMonth(DateTime(_month.year, _month.month + dir)))
      : _turnWith(dir, () => _setYear(_month.year + dir));

  /// Phone: step one page at a time, crossing into the neighbouring week.
  void _shiftPage(int dir) {
    PaperSounds.instance.pageTurn();
    final h = _half + dir;
    if (h == 0 || h == 1) {
      setState(() => _half = h);
    } else {
      _setWeek(DateTime(_monday.year, _monday.month, _monday.day + 7 * dir),
          half: dir > 0 ? 0 : 1);
    }
  }

  void _goToToday() {
    if (_mode == _ViewMode.notebook) {
      return _setWeek(_mondayOf(DateTime.now()),
          half: DateTime.now().weekday >= 5 ? 1 : 0);
    }
    if (_mode == _ViewMode.month) return _setMonth(DateTime.now());
    if (_mode == _ViewMode.year) {
      _month = DateTime(DateTime.now().year, DateTime.now().month);
      return _setYear(DateTime.now().year);
    }
    final now = DateTime.now();
    if (_phone) {
      _setWeek(_mondayOf(now), half: now.weekday >= 5 ? 1 : 0);
    } else {
      _flipTo(_mondayOf(now));
    }
  }

  void _selectMode(_ViewMode mode) {
    Navigator.of(context).pop(); // close the drawer
    if (mode == _mode) return;
    if (mode == _ViewMode.notebook) {
      setState(() => _mode = _ViewMode.notebook);
    } else if (mode == _ViewMode.week) {
      _setWeek(_monday);
    } else if (mode == _ViewMode.year) {
      _setYear(_mode == _ViewMode.month
          ? _month.year
          : DateTime(_monday.year, _monday.month, _monday.day + 3).year);
    } else {
      // Show the month containing the week currently open (by its Thursday).
      _setMonth(DateTime(_monday.year, _monday.month, _monday.day + 3));
    }
  }

  /// The picture the open week or month wears, if any.
  PageArt? get _themeArt => switch (_mode) {
        _ViewMode.week => ThemeBook.instance
            .resolve([weekScope(_monday), monthScopeOfWeek(_monday)]),
        _ViewMode.month =>
          ThemeBook.instance.resolve([monthScope(_month.year, _month.month)]),
        _ => null,
      };

  String get _title {
    if (_mode == _ViewMode.notebook) return tr('Notes');
    if (_mode == _ViewMode.year) return '${_month.year}';
    if (_mode == _ViewMode.month) {
      return '${monthNames[_month.month - 1]} ${_month.year}';
    }
    final sunday = DateTime(_monday.year, _monday.month, _monday.day + 6);
    final start = monthDay(_monday);
    final end = sunday.month == _monday.month
        ? '${sunday.day}${L10n.isGerman ? '.' : ''}'
        : monthDay(sunday);
    return '$start – $end, ${sunday.year}';
  }

  Section _section(int i) {
    if (i < 7) {
      final date = DateTime(_monday.year, _monday.month, _monday.day + i);
      return Section(
        storageKey: _key(date),
        events: _events[_key(date)] ?? const [],
        title: dayNames[i],
        dateLabel: '${date.day}',
        isToday: _key(date) == _key(DateTime.now()),
        isWeekend: i >= 5,
        color: _dayColors[_key(date)],
        onStyle: () => _styleDay(date),
        date: date,
        // Always shown; on platforms without a calendar backend, saving
        // reports "No calendar is available" instead of hiding the UI.
        onCreateEvent: ({required title, required start, required end, required isAllDay, required attendees, calendarId}) =>
            addEvent(
                title: title,
                start: start,
                end: end,
                isAllDay: isAllDay,
                attendees: attendees,
                calendarId: calendarId),
        canInvite: true,
        onEventTap: _editEvent,
        onAddPhoto: () => addPhotoTo(context, _key(date)),
      );
    }
    return Section(
      storageKey: 'notes-${_key(_monday)}',
      title: tr('EXTRA NOTES'),
      onAddPhoto: () => addPhotoTo(context, 'notes-${_key(_monday)}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sections = _mode == _ViewMode.week
        ? [for (var i = 0; i < 8; i++) _section(i)]
        : const <Section>[];
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: _deskColor,
      // In the week view the keyboard overlays the pages instead of squeezing
      // them; _Page makes room for the day being typed in itself.
      resizeToAvoidBottomInset: _mode != _ViewMode.week,
      drawer: _MenuDrawer(
        mode: _mode,
        onSelectMode: _selectMode,
        onSettings: _openSettings,
        onTheme: _mode == _ViewMode.week || _mode == _ViewMode.month
            ? () {
                Navigator.of(context).pop(); // close the drawer
                _openThemeSheet();
              }
            : null,
        onExport: () {
          Navigator.of(context).pop(); // close the drawer
          _exportPdf();
        },
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              _Header(
                title: _title,
                onMenu: () => _scaffoldKey.currentState?.openDrawer(),
                onPrev: () => _shift(-1),
                onNext: () => _shift(1),
                onToday: _goToToday,
                onSync: () {
                  _loadEvents();
                  SyncEngine.instance.syncNow();
                },
                onFilterChanged: _loadEvents,
                onConnect: _supported && !_hasAccess
                    ? () => _loadEvents(requestAccess: true)
                    : null,
                showPen: _mode == _ViewMode.week || _mode == _ViewMode.notebook,
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 250),
                child: _mode == _ViewMode.week || _mode == _ViewMode.notebook
                    ? const _InkToolbar()
                    : const SizedBox(width: double.infinity),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListenableBuilder(
                  listenable: Listenable.merge(
                      [ThemeBook.instance, EffectsSettings.instance]),
                  builder: (context, book) =>
                      PageThemeScope(art: _themeArt, child: book!),
                child: LayoutBuilder(builder: (context, box) {
                  _bookArea = box.biggest; // the PDF export lays pages out to match
                  return ZoomGesture(
                  onZoomOut: _zoomOut,
                  onZoomIn: _zoomIn,
                  child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 380),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  layoutBuilder: (current, previous) => Stack(
                    fit: StackFit.expand,
                    children: [...previous, ?current],
                  ),
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                      scale: Tween(begin: 0.97, end: 1.0).animate(anim),
                      child: child,
                    ),
                  ),
                  child: KeyedSubtree(
                    key: ValueKey(_mode),
                    child: _mode == _ViewMode.notebook
                    ? NotesPagesView(key: _notesKey, notes: _notes)
                    : _mode == _ViewMode.year
                    ? _spreadOrTurn(_yearSpread().pages, phoneChild: _yearSpread())
                    : _mode == _ViewMode.month
                    ? _spreadOrTurn(_monthSpread().pages,
                        phoneChild: _monthSpread())
                    : GestureDetector(
                        // Swipe the book sideways to turn the page.
                        onHorizontalDragEnd: (d) {
                          final v = d.primaryVelocity ?? 0;
                          if (v < -300) _shift(1);
                          if (v > 300) _shift(-1);
                        },
                        child: _phone
                            ? _BookFrame(
                                child: _Page(
                                    sections: sections.sublist(
                                        _half * 4, _half * 4 + 4),
                                    notes: _notes))
                            : _turning == null || _turnMode != _mode
                            ? _Book(
                                // Left page: Mon–Thu. Right: Fri–Sun + notes.
                                left: _Page(
                                    sections: sections.sublist(0, 4),
                                    notes: _notes),
                                right: _Page(
                                    sections: sections.sublist(4, 8),
                                    notes: _notes),
                              )
                            : _TurningBook(
                                animation: _turnCtl,
                                onReady: _startTurn,
                                turn: _turning!,
                                newLeft: _Page(
                                    sections: sections.sublist(0, 4),
                                    notes: _notes),
                                newRight: _Page(
                                    sections: sections.sublist(4, 8),
                                    notes: _notes),
                              ),
                      ),
                  ),
                ),
                );
                }),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuDrawer extends StatelessWidget {
  const _MenuDrawer({
    required this.mode,
    required this.onSelectMode,
    required this.onSettings,
    required this.onExport,
    this.onTheme,
  });

  final VoidCallback onExport;

  /// Null where a picture makes no sense (year, notes).
  final VoidCallback? onTheme;
  final _ViewMode mode;
  final ValueChanged<_ViewMode> onSelectMode;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      backgroundColor: _paperColor,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Text(tr('Calendar'),
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w300,
                      color: _inkColor)),
            ),
            Divider(height: 1, color: _ruleColor),
            ListTile(
              leading: Icon(Icons.view_week_outlined, color: _inkColor),
              title: Text(tr('Week')),
              selected: mode == _ViewMode.week,
              selectedColor: _inkColor,
              selectedTileColor: Palette.selected,
              onTap: () => onSelectMode(_ViewMode.week),
            ),
            ListTile(
              leading:
                  Icon(Icons.calendar_view_month_outlined, color: _inkColor),
              title: Text(tr('Month')),
              selected: mode == _ViewMode.month,
              selectedColor: _inkColor,
              selectedTileColor: Palette.selected,
              onTap: () => onSelectMode(_ViewMode.month),
            ),
            ListTile(
              leading: Icon(Icons.calendar_month_outlined, color: _inkColor),
              title: Text(tr('Year')),
              selected: mode == _ViewMode.year,
              selectedColor: _inkColor,
              selectedTileColor: Palette.selected,
              onTap: () => onSelectMode(_ViewMode.year),
            ),
            Divider(height: 1, color: _ruleColor),
            ListTile(
              leading: Icon(Icons.edit_note_outlined, color: _inkColor),
              title: Text(tr('Notes')),
              selected: mode == _ViewMode.notebook,
              selectedColor: _inkColor,
              selectedTileColor: Palette.selected,
              onTap: () => onSelectMode(_ViewMode.notebook),
            ),
            if (onTheme != null)
              ListTile(
                leading: Icon(Icons.image_outlined, color: _inkColor),
                title: Text(tr('Page picture')),
                onTap: onTheme,
              ),
            ListTile(
              leading: Icon(Icons.picture_as_pdf_outlined, color: _inkColor),
              title: Text(tr('Export as PDF')),
              onTap: onExport,
            ),
            ListTile(
              leading: Icon(Icons.settings_outlined, color: _inkColor),
              title: Text(tr('Settings')),
              onTap: onSettings,
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.onMenu,
    required this.onPrev,
    required this.onNext,
    required this.onToday,
    required this.onSync,
    required this.onFilterChanged,
    this.onConnect,
    this.showPen = false,
  });

  /// Whether to offer the handwriting pen button.
  final bool showPen;

  final String title;
  final VoidCallback onMenu, onPrev, onNext, onToday, onSync, onFilterChanged;

  /// Non-null when the device calendar is available but not yet connected.
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
            tooltip: tr('Menu'),
            onPressed: onMenu,
            icon: Icon(Icons.menu, color: _inkColor)),
        const SizedBox(width: 4),
        Flexible(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: _inkColor, fontSize: 20, fontWeight: FontWeight.w300)),
        ),
        const Spacer(),
        if (onConnect != null)
          TextButton(
              onPressed: onConnect,
              child: Text(tr('Connect calendar'),
                  style: TextStyle(color: _mutedColor))),
        TextButton(
            onPressed: onToday,
            child: Text(tr('Today'), style: TextStyle(color: _mutedColor))),
        _CalendarFilter(onChanged: onFilterChanged),
        ListenableBuilder(
          listenable: SyncEngine.instance,
          builder: (context, _) {
            final sync = SyncEngine.instance;
            return IconButton(
              tooltip: sync.error ?? tr('Sync now'),
              visualDensity: VisualDensity.compact,
              onPressed: sync.running ? null : onSync,
              icon: sync.running
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: _mutedColor))
                  : Icon(
                      sync.error != null ? Icons.sync_problem : Icons.sync,
                      color: sync.error != null
                          ? Theme.of(context).colorScheme.error
                          : _mutedColor),
            );
          },
        ),
        if (showPen)
          ListenableBuilder(
            listenable: InkSettings.instance,
            builder: (context, _) => IconButton(
              tooltip: tr('Handwriting'),
              onPressed: InkSettings.instance.togglePen,
              isSelected: InkSettings.instance.penOn,
              icon: Icon(Icons.edit_outlined, color: _mutedColor),
              selectedIcon: Icon(Icons.edit, color: _inkColor),
            ),
          ),
        IconButton(
            onPressed: onPrev,
            icon: Icon(Icons.chevron_left, color: _inkColor)),
        IconButton(
            onPressed: onNext,
            icon: Icon(Icons.chevron_right, color: _inkColor)),
      ],
    );
  }
}

/// Top-bar menu that switches individual calendars on and off.
class _CalendarFilter extends StatelessWidget {
  const _CalendarFilter({required this.onChanged});
  final VoidCallback onChanged;

  Future<void> _open(BuildContext context) async {
    final service = CalendarService.instance;
    final calendars = await service.listCalendars();
    if (!context.mounted || calendars.isEmpty) return;
    final visible = <String, bool>{
      for (final c in calendars) c.id: await service.isCalendarVisible(c.id)
    };
    if (!context.mounted) return;
    final box = context.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final size = MediaQuery.of(context).size;
    await showMenu<void>(
      context: context,
      position: RelativeRect.fromLTRB(
          origin.dx, origin.dy + box.size.height, size.width - origin.dx, 0),
      items: [
        PopupMenuItem<void>(
          enabled: false,
          padding: EdgeInsets.zero,
          child: StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final c in calendars)
                  CheckboxListTile(
                    dense: true,
                    value: visible[c.id],
                    title: Text(
                        c.accountName == null || c.accountName!.isEmpty
                            ? c.name
                            : '${c.name} · ${c.accountName}',
                        overflow: TextOverflow.ellipsis),
                    onChanged: (v) {
                      setState(() => visible[c.id] = v ?? true);
                      service.setCalendarVisible(c.id, v ?? true).then(
                          (_) => onChanged());
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => IconButton(
      tooltip: tr('Calendars'),
      visualDensity: VisualDensity.compact,
      onPressed: () => _open(context),
      icon: Icon(Icons.filter_list, color: _mutedColor));
}

/// Two pages with a spine in the middle, like an open book.
class _Book extends StatelessWidget {
  const _Book({required this.left, required this.right});

  final Widget left, right;

  @override
  Widget build(BuildContext context) {
    return _BookFrame(
      child: Row(
        children: [
          Expanded(child: left),
          const _Spine(),
          Expanded(child: right),
        ],
      ),
    );
  }
}

/// The paper, border and rounded corners around the open pages.
class _BookFrame extends StatelessWidget {
  const _BookFrame({required this.child, this.clip = true});

  final Widget child;

  /// Off while a leaf is turning, so its raised edge can rise past the frame.
  final bool clip;

  @override
  Widget build(BuildContext context) {
    final art = PageThemeScope.of(context);
    // The week's or month's picture: a strip above the pages, or a faint
    // watermark behind them.
    var body = child;
    if (art != null && art.style == ThemeStyle.strip) {
      body = LayoutBuilder(builder: (context, box) {
        if (!box.hasBoundedHeight) return child;
        final h = themeStripHeight(box.maxHeight);
        return Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(themeStripInset, themeStripInset,
                themeStripInset, themeStripInset - 6),
            child: SizedBox(
              height: h - themeStripInset - (themeStripInset - 6),
              width: double.infinity,
              child: _ThemeStrip(art: art),
            ),
          ),
          Expanded(child: child),
        ]);
      });
    }
    // Grain and page edges, if switched on, lie under and over the pages.
    final textured = EffectsSettings.instance.paperTexture;
    final watermark = art != null && art.style == ThemeStyle.watermark;
    final inner = !textured && !watermark
        ? body
        : Stack(fit: StackFit.passthrough, children: [
            if (watermark)
              Positioned.fill(
                child: IgnorePointer(
                    child: ThemePicture(art: art, opacity: Palette.dark ? 0.14 : 0.10)),
              ),
            if (textured)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                      child: CustomPaint(painter: _GrainPainter(dark: Palette.dark))),
                ),
              ),
            body,
            if (textured)
              Positioned.fill(
                child: IgnorePointer(
                    child: CustomPaint(painter: _EdgesPainter(dark: Palette.dark))),
              ),
          ]);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _paperColor,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _ruleColor),
      ),
      child: clip
          ? ClipRRect(borderRadius: BorderRadius.circular(6), child: inner)
          : inner,
    );
  }
}

/// The picture across the top of the open book: slightly faded into the
/// paper, with square-ish corners and a hairline.
class _ThemeStrip extends StatelessWidget {
  const _ThemeStrip({required this.art});

  final PageArt art;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: _ruleColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: Stack(fit: StackFit.expand, children: [
          ThemePicture(art: art),
          // A veil of paper colour so it sits on the page, not above it.
          ColoredBox(color: _paperColor.withValues(alpha: 0.14)),
        ]),
      ),
    );
  }
}

/// The fold between the two pages: one straight, minimal line.
class _Spine extends StatelessWidget {
  const _Spine();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _spineWidth,
      child: Center(
        child: Container(
          width: 1,
          color: Palette.dark ? const Color(0xFF8A8A8A) : Colors.black,
        ),
      ),
    );
  }
}

class Section {
  const Section({
    required this.storageKey,
    required this.title,
    this.events = const [],
    this.dateLabel,
    this.isToday = false,
    this.isWeekend = false,
    this.color,
    this.onStyle,
    this.date,
    this.onCreateEvent,
    this.canInvite = false,
    this.onEventTap,
    this.onAddPhoto,
  });

  final String storageKey, title;

  /// Opens the picture chooser for this section; null hides the button.
  final VoidCallback? onAddPhoto;

  /// Called when an event line is tapped, to edit it.
  final ValueChanged<CalendarEvent>? onEventTap;
  final List<CalendarEvent> events;
  final String? dateLabel;
  final bool isToday, isWeekend;

  /// Optional ARGB day colour, and the callback that opens the colour picker.
  final int? color;
  final VoidCallback? onStyle;

  /// When [onCreateEvent] is set, the day shows an "add event" line.
  final DateTime? date;
  final CreateEvent? onCreateEvent;
  final bool canInvite;
}

class _Page extends StatefulWidget {
  const _Page({required this.sections, required this.notes});

  final List<Section> sections;
  final Notes notes;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  static const _pad = 9.0;
  static const _compact = 44.0; // a squeezed day: its header and a sliver

  int? _focused;

  /// Distance from the page's bottom edge to the bottom of the screen,
  /// measured after layout; the keyboard covers whatever reaches below it.
  double _gapBelow = 0;

  void _measure() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
    final gap = MediaQuery.sizeOf(context).height - bottom;
    if ((gap - _gapBelow).abs() > 0.5) setState(() => _gapBelow = gap);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final sections = widget.sections;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: _pad),
      child: LayoutBuilder(builder: (context, box) {
        final h = box.maxHeight;
        final n = sections.length;
        final normal = h / n;
        final heights = List<double>.filled(n, normal);
        var shift = 0.0;
        final f = _focused;
        if (inset > 0 && f != null && f < n) {
          // The day being typed in keeps its full size; the others shrink to
          // make room above the keyboard, down to a header strip. If that is
          // still not enough, the page slides up so the day stays visible
          // and the rest goes behind the keyboard.
          final visible = h + _pad - math.max(0.0, inset - _gapBelow);
          final other =
              ((visible - normal) / (n - 1)).clamp(_compact, normal);
          for (var i = 0; i < n; i++) {
            if (i != f) heights[i] = other;
          }
          final bottom = other * f + normal;
          shift = math.max(0.0, bottom - visible);
        }
        return ClipRect(
          child: Transform.translate(
            offset: Offset(0, -shift),
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < n; i++)
                    SizedBox(
                      key: ValueKey(sections[i].storageKey),
                      height: heights[i],
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onFocusChange: (has) {
                          if (!mounted) return;
                          if (has) {
                            setState(() => _focused = i);
                          } else if (_focused == i) {
                            setState(() => _focused = null);
                          }
                        },
                        child: ClipRect(
                          child: _SectionView(
                              section: sections[i], notes: widget.notes),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
}

class _SectionView extends StatelessWidget {
  const _SectionView({required this.section, required this.notes});

  final Section section;
  final Notes notes;

  @override
  Widget build(BuildContext context) {
    final color = section.isWeekend ? _mutedColor : _inkColor;
    final tint =
        section.color == null ? null : Palette.day(Color(section.color!));
    return Stack(children: [
      Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: Container(
      decoration: BoxDecoration(
        color: tint?.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Stack(children: [
      Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: section.onStyle,
          child: Container(
          decoration: BoxDecoration(
            color: tint,
            borderRadius: tint == null
                ? null
                : const BorderRadius.vertical(top: Radius.circular(4)),
            border: Border(bottom: BorderSide(color: _ruleColor)),
          ),
          padding: EdgeInsets.only(bottom: 2, left: tint == null ? 0 : 6, right: tint == null ? 0 : 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              if (section.dateLabel != null) ...[
                Text(section.dateLabel!,
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w300,
                        color: color)),
                const SizedBox(width: 8),
              ],
              Text(section.title,
                  style: TextStyle(
                      fontSize: 12,
                      letterSpacing: 1.2,
                      color: color)),
              const Spacer(),
              if (section.onAddPhoto != null)
                Tooltip(
                  message: tr('Add a photo'),
                  child: InkWell(
                    onTap: section.onAddPhoto,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Icon(Icons.add_photo_alternate_outlined,
                          size: 17, color: _mutedColor.withValues(alpha: 0.75)),
                    ),
                  ),
                ),
              if (section.isToday) ...[
                const SizedBox(width: 6),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                      color: _accentColor, shape: BoxShape.circle),
                ),
              ],
            ],
          ),
        ),
        ),
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            // Events take whole ruled lines, at most 60% of the section.
            final composer = section.onCreateEvent != null && section.date != null;
            final maxLines =
                ((box.maxHeight * 0.6 / _lineHeight).floor() - (composer ? 1 : 0))
                    .clamp(0, 1000);
            final events = section.events;
            final overflow = events.length > maxLines;
            final shown = overflow
                ? events.take((maxLines - 1).clamp(0, maxLines)).toList()
                : events;
            final more = events.length - shown.length;
            final lines = shown.length + (more > 0 && maxLines > 0 ? 1 : 0);
            return CustomPaint(
              painter: const _RulesPainter(),
              child: Stack(children: [
                Positioned.fill(child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final e in shown)
                    _EventLine(
                        event: e,
                        onTap: section.onEventTap == null
                            ? null
                            : () => section.onEventTap!(e)),
                  if (more > 0 && maxLines > 0)
                    _EventLine.more(count: more),
                  if (composer)
                    _EventComposer(
                      key: ValueKey('compose/${section.storageKey}'),
                      date: section.date!,
                      onCreate: section.onCreateEvent!,
                      canInvite: section.canInvite,
                    ),
                  Expanded(
                    child: ListenableBuilder(
                      listenable: InkSettings.instance,
                      builder: (context, _) => TextField(
                      // New key per section so text doesn't leak across weeks.
                      key: ValueKey('${section.storageKey}/$lines'),
                      controller: TextEditingController(
                          text: notes[section.storageKey]),
                      onChanged: (v) => notes[section.storageKey] = v,
                      maxLines: null,
                      expands: true,
                      // The system's own handwriting-to-text would compete
                      // with the ink layer.
                      stylusHandwritingEnabled: !InkSettings.instance.penOn,
                      cursorColor: _accentColor,
                      style: TextStyle(
                        fontSize: 16,
                        color: _inkColor,
                        height: _lineHeight / 16,
                      ),
                      strutStyle: const StrutStyle(
                          fontSize: 16,
                          height: _lineHeight / 16,
                          forceStrutHeight: true),
                      decoration: const InputDecoration(
                        isCollapsed: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    )),
                  ),
                ],
                )),
              ]),
            );
          }),
        ),
      ],
      ),
      ]),
      ),
      ),
      Positioned.fill(child: SectionPhotos(section: section.storageKey)),
      // Handwriting covers the section and a margin around it, so a stroke
      // starting just beside the date still lands on the page.
      Positioned.fill(child: _SectionInk(storageKey: section.storageKey)),
      ]);
  }
}

/// One read-only calendar event, occupying exactly one ruled line.
class _EventLine extends StatelessWidget {
  const _EventLine({required CalendarEvent this.event, this.onTap})
      : moreCount = 0;
  const _EventLine.more({required int count})
      : event = null,
        onTap = null,
        moreCount = count;

  final VoidCallback? onTap;
  final CalendarEvent? event;
  final int moreCount;

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final e = event;
    final time = e == null
        ? ''
        : e.isAllDay
            ? tr('All day')
            : '${_two(e.start.hour)}:${_two(e.start.minute)}';
    return InkWell(
      onTap: onTap,
      child: SizedBox(
      height: _lineHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (e != null) ...[
            SizedBox(
              width: 52,
              child: Text(time,
                  style: TextStyle(fontSize: 12, color: _mutedColor)),
            ),
            Expanded(
              child: Text(e.title.isEmpty ? tr('(No title)') : e.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: _inkColor)),
            ),
          ] else
            Text(tr('+{n} more', {'n': moreCount}),
                style: TextStyle(fontSize: 12, color: _mutedColor)),
        ],
      ),
    ));
  }
}

/// Horizontal ruled lines, aligned to the text line height.
class _RulesPainter extends CustomPainter {
  const _RulesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _ruleColor
      ..strokeWidth = 1;
    for (var y = _lineHeight - 3; y < size.height; y += _lineHeight) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_RulesPainter old) => true;
}

/// Month overview: the days of the month listed like a notebook index, 1–16
/// on the left page and 17–end plus notes on the right. Weeks are separated
/// by a darker rule above each Monday.
class _MonthSpread extends StatelessWidget {
  const _MonthSpread({
    required this.month,
    required this.events,
    required this.notes,
    required this.dayColors,
    required this.onDayTap,
    required this.onDayStyle,
    required this.onEventTap,
  });

  final ValueChanged<CalendarEvent> onEventTap;
  final DateTime month;
  final Map<String, List<CalendarEvent>> events;
  final Notes notes;
  final Map<String, int> dayColors;
  final ValueChanged<DateTime> onDayTap;
  final ValueChanged<DateTime> onDayStyle;

  static const _perPage = 16;

  int get _days => DateTime(month.year, month.month + 1, 0).day;

  Widget _row(int day, {required bool phone}) {
    final date = DateTime(month.year, month.month, day);
    final child = _DayRow(
      date: date,
      events: events[_key(date)] ?? const [],
      color: dayColors[_key(date)],
      onTap: () => onDayTap(date),
      onLongPress: () => onDayStyle(date),
      onEventTap: onEventTap,
      dense: phone,
    );
    return phone ? SizedBox(height: 30, child: child) : Expanded(child: child);
  }

  /// Left and right pages of the two-page layout.
  (Widget, Widget) pages() {
    final days = _days;
    final leftCount = days < _perPage ? days : _perPage;
    final rightDays = days - leftCount;
    // Rows left over on the right page become the month's notes area.
    final noteRows = _perPage - rightDays;
    Widget row(int d) => _row(d, phone: false);
    return (
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(children: [
          for (var d = 1; d <= leftCount; d++) row(d),
          // Keep row heights identical to the right page on short months.
          for (var i = leftCount; i < _perPage; i++) const Spacer(),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(children: [
          for (var d = _perPage + 1; d <= days; d++) row(d),
          Expanded(
            flex: noteRows,
            child: _MonthNotes(
              storageKey: 'month-${_key(month)}',
              notes: notes,
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Phone: one page, scrolling, instead of a cramped two-page spread.
    if (MediaQuery.sizeOf(context).width < 600) {
      return _BookFrame(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          children: [
            for (var d = 1; d <= _days; d++) _row(d, phone: true),
            SizedBox(
              height: 220,
              child: _MonthNotes(
                  storageKey: 'month-${_key(month)}', notes: notes),
            ),
          ],
        ),
      );
    }
    final (left, right) = pages();
    return _Book(left: left, right: right);
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({
    required this.date,
    required this.events,
    required this.onTap,
    required this.onLongPress,
    required this.onEventTap,
    this.color,
    this.dense = false,
  });

  final ValueChanged<CalendarEvent> onEventTap;

  final DateTime date;
  final List<CalendarEvent> events;
  final VoidCallback onTap, onLongPress;
  final int? color;

  /// Smaller type for phones.
  final bool dense;

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final isToday = _key(date) == _key(DateTime.now());
    final isWeekend = date.weekday >= DateTime.saturday;
    final textColor = isWeekend ? _mutedColor : _inkColor;
    final startsWeek = date.weekday == DateTime.monday && date.day != 1;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        decoration: BoxDecoration(
          color: color == null ? null : Palette.day(Color(color!)).withValues(alpha: 0.6),
          border: Border(
            top: startsWeek
                ? BorderSide(color: _mutedColor)
                : BorderSide.none,
            bottom: BorderSide(color: _ruleColor),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: dense ? 22 : 24,
              height: dense ? 18 : 20,
              alignment: Alignment.center,
              decoration: isToday
                  ? BoxDecoration(
                      color: _accentColor,
                      borderRadius: BorderRadius.circular(10))
                  : null,
              child: Text('${date.day}',
                  style: TextStyle(
                      fontSize: dense ? 11 : 12,
                      fontWeight: FontWeight.w300,
                      color: isToday ? _paperColor : textColor)),
            ),
            SizedBox(
              width: dense ? 16 : 20,
              child: Text(dayNames[date.weekday - 1][0],
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: dense ? 9 : 10, color: _mutedColor)),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(children: [
                for (var i = 0; i < events.length; i++) ...[
                  if (i > 0)
                    Text('  ·  ',
                        style: TextStyle(
                            fontSize: dense ? 10 : 11, color: _mutedColor)),
                  Flexible(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onEventTap(events[i]),
                      child: Text.rich(
                        TextSpan(children: [
                          if (!events[i].isAllDay)
                            TextSpan(
                                text:
                                    '${_two(events[i].start.hour)}:${_two(events[i].start.minute)} ',
                                style: TextStyle(color: _mutedColor)),
                          TextSpan(
                              text: events[i].title.isEmpty
                                  ? tr('(No title)')
                                  : events[i].title),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: dense ? 10 : 11, color: _inkColor),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthNotes extends StatelessWidget {
  const _MonthNotes({required this.storageKey, required this.notes});

  final String storageKey;
  final Notes notes;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(top: 4, bottom: 2),
          child: Text(tr('NOTES'),
              style: TextStyle(
                  fontSize: 12, letterSpacing: 1.2, color: _mutedColor)),
        ),
        Expanded(
          child: CustomPaint(
            painter: const _RulesPainter(),
            child: TextField(
              key: ValueKey(storageKey),
              controller: TextEditingController(text: notes[storageKey]),
              onChanged: (v) => notes[storageKey] = v,
              maxLines: null,
              expands: true,
              cursorColor: _accentColor,
              style: TextStyle(
                  fontSize: 16, color: _inkColor, height: _lineHeight / 16),
              strutStyle: const StrutStyle(
                  fontSize: 16, height: _lineHeight / 16, forceStrutHeight: true),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Pen colours, eraser, undo and the show/hide switch for the ink layer;
/// only present while the pen is armed.
class _InkToolbar extends StatelessWidget {
  const _InkToolbar();

  @override
  Widget build(BuildContext context) {
    final ink = InkSettings.instance;
    return ListenableBuilder(
      listenable: ink,
      builder: (context, _) {
        if (!ink.penOn) return const SizedBox(width: double.infinity);
        Widget tool(IconData icon, String tip, bool on, VoidCallback? tap) =>
            IconButton(
              tooltip: tip,
              visualDensity: VisualDensity.compact,
              onPressed: tap,
              icon: Icon(icon,
                  size: 20, color: on ? _inkColor : _mutedColor),
              style: on
                  ? IconButton.styleFrom(backgroundColor: Palette.selected)
                  : null,
            );
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (var i = 0; i < InkPalette.count; i++)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => ink.setColor(i),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: InkPalette.resolve(i),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: !ink.erasing && ink.color == i
                                ? _mutedColor
                                : Colors.transparent,
                            width: 2),
                      ),
                    ),
                  ),
                ),
              Builder(builder: (context) {
                final custom = InkPalette.isCustom(ink.color);
                final selected = custom && !ink.erasing;
                return InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () async {
                    final c = await pickColorOnWheel(
                        context, InkPalette.resolve(ink.color));
                    if (c != null) ink.setColor(InkPalette.fromColor(c));
                  },
                  child: Tooltip(
                    message: tr('Color wheel'),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: custom ? InkPalette.resolve(ink.color) : null,
                          gradient: custom
                              ? null
                              : const SweepGradient(colors: [
                                  Color(0xFFFF0000),
                                  Color(0xFFFFFF00),
                                  Color(0xFF00FF00),
                                  Color(0xFF00FFFF),
                                  Color(0xFF0000FF),
                                  Color(0xFFFF00FF),
                                  Color(0xFFFF0000),
                                ]),
                          border: Border.all(
                              color: selected
                                  ? _mutedColor
                                  : Colors.transparent,
                              width: 2),
                        ),
                      ),
                    ),
                  ),
                );
              }),
              PopupMenuButton<InkTool>(
                tooltip: tr('Pen type'),
                initialValue: ink.tool,
                onSelected: ink.setTool,
                itemBuilder: (context) => [
                  for (final t in InkTool.values)
                    PopupMenuItem(
                      value: t,
                      child: Row(children: [
                        Icon(_toolIcon(t), size: 20, color: _inkColor),
                        const SizedBox(width: 12),
                        Text(tr(InkSettings.nameOf(t))),
                      ]),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: !ink.erasing && !ink.lassoing
                        ? Palette.selected
                        : null,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_toolIcon(ink.tool), size: 20, color: _inkColor),
                    Icon(Icons.arrow_drop_down, size: 18, color: _mutedColor),
                  ]),
                ),
              ),
              tool(Icons.highlight_alt, tr('Select and move'), ink.lassoing,
                  () => ink.setLassoing(!ink.lassoing)),
              tool(Icons.auto_fix_normal_outlined, tr('Eraser'), ink.erasing,
                  () => ink.setErasing(!ink.erasing)),
              ValueListenableBuilder<int>(
                valueListenable: InkBook.instance.undoDepth,
                builder: (context, n, _) => tool(Icons.undo, tr('Undo'), false,
                    n > 0 ? InkBook.instance.undo : null),
              ),
              tool(Icons.visibility_off_outlined, tr('Hide handwriting'), false,
                  () => ink.setVisible(false)),
            ],
          ),
        );
      },
    );
  }
}

IconData _toolIcon(InkTool t) => switch (t) {
      InkTool.pen => Icons.edit_outlined,
      InkTool.pencil => Icons.draw_outlined,
      InkTool.fountain => Icons.history_edu_outlined,
      InkTool.marker => Icons.brush_outlined,
      InkTool.highlighter => Icons.border_color_outlined,
    };

/// The handwriting layer of one section, above its text.
class _SectionInk extends StatelessWidget {
  const _SectionInk({required this.storageKey});

  final String storageKey;

  @override
  Widget build(BuildContext context) {
    final book = InkBook.instance, ink = InkSettings.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([ink, book.revisionOf(storageKey)]),
      builder: (context, _) {
        if (!ink.visible) return const SizedBox.shrink();
        return InkCanvas(
          strokes: book.strokesOf(storageKey),
          resolveColor: InkPalette.resolve,
          enabled: ink.penOn,
          erasing: ink.erasing,
          lassoing: ink.lassoing,
          tool: ink.tool,
          color: ink.color,
          width: ink.width,
          fingerDraws: ink.fingerDraws,
          onStroke: (s) => book.add(storageKey, s),
          onErase: (hit) => book.erase(storageKey, hit),
          onReplace: (old, moved) => book.replace(storageKey, old, moved),
          onDrawStart: PaperSounds.instance.penDown,
          onDrawSpeed: PaperSounds.instance.penSpeed,
          onDrawEnd: PaperSounds.instance.penUp,
        );
      },
    );
  }
}
