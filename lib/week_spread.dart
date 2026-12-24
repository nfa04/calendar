import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show
        HorizontalDragGestureRecognizer,
        PointerDeviceKind,
        TapGestureRecognizer,
        kTouchSlop;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show rootBundle, HardwareKeyboard, KeyEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as contacts;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'problems.dart';
import 'signed_out_banner.dart';
import 'status_line.dart';
import 'calendar/calendar_service.dart';
import 'calendar/offline_calendar.dart';
import 'l10n.dart';
import 'color_wheel.dart';
import 'effects_settings.dart';
import 'export/export_style.dart';
import 'export/pdf_export.dart';
import 'ink_book.dart';
import 'notes_book.dart';
import 'page_decor.dart';
import 'page_themes.dart';
import 'paper_sounds.dart';
import 'photos.dart';
import 'reminders/reminders.dart';
import 'contact_accounts.dart';
import 'settings_page.dart';
import 'style_card.dart';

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
part 'month_grid.dart';

Color get _deskColor => Palette.desk;
Color get _paperColor => Palette.paper;
Color get _inkColor => Palette.ink;
Color get _mutedColor => Palette.muted;
Color get _ruleColor => Palette.rule;
Color get _accentColor => Palette.ink;
const _lineHeight = 28.0;

/// Line height of the day being typed in on a phone: roomier to tap and read.
const _focusLineHeight = 36.0;

/// The line height of the day below it, which eases between [_lineHeight] and
/// [_focusLineHeight] as a day comes into focus.
class _LineScope extends InheritedWidget {
  const _LineScope({required this.line, required super.child});

  final double line;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LineScope>()?.line ??
      _lineHeight;

  @override
  bool updateShouldNotify(_LineScope old) => line != old.line;
}

/// The height factor that makes [fontSize] text take exactly [line] at the
/// phone's own text size. A plain `line / fontSize` grows with that setting
/// while the rules don't, so the text drifts off them line by line.
double _lineFactor(BuildContext context, double line, double fontSize) =>
    line / MediaQuery.textScalerOf(context).scale(fontSize);

/// A caret as tall as [fontSize] letters at the phone's text size, never
/// taller than the ruled line (a full-height one runs through the rule).
double _caretHeight(BuildContext context, double fontSize, double line) =>
    math.min(MediaQuery.textScalerOf(context).scale(fontSize) * 1.2, line);

/// Strut that pins every text on a ruled line to the same baseline as the
/// 16px note text, whatever its own font size, so rows sit on the rules.
StrutStyle _lineStrut(BuildContext context, double line) => StrutStyle(
    fontSize: 16, height: _lineFactor(context, line, 16), forceStrutHeight: true);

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
              style: TextStyle(fontSize: 16, color: _inkColor),
            ),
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

/// The sync button: a failed sync is shown (a tooltip can't be hovered on an
/// iPad), then it tries again.
void _syncPressed(BuildContext context, String? error, VoidCallback sync) {
  if (error != null) {
    if (ProblemCenter.instance.active.any((p) => p.source == 'sync')) {
      showProblemDetails(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error),
        duration: const Duration(seconds: 10),
      ));
    }
  }
  sync();
}

/// Runs a save from a place with no editor open; says so when it fails.
Future<void> _saveShowingErrors(
    BuildContext context, Future<void> Function() save) async {
  try {
    await save();
  } catch (err) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(tr('Could not change event: {error}', {'error': err})),
      duration: const Duration(seconds: 10),
      action: SnackBarAction(
          label: tr('Try again'), onPressed: () => _saveShowingErrors(context, save)),
    ));
  }
}

/// The events of each day from [first] on, for [days] days (see
/// [_WeekPlannerScreenState._groupByDay]). [days] is a count of calendar
/// days (use [calendarDaysBetween]).
@visibleForTesting
Map<String, List<CalendarEvent>> groupEventsByDay(
  DateTime first,
  int days,
  List<CalendarEvent> events,
) {
  final midnights = [
    for (var i = 0; i <= days; i++)
      DateTime(first.year, first.month, first.day + i),
  ];
  final at = [for (final m in midnights) m.microsecondsSinceEpoch];
  // The first midnight later than [t] (or, with [orEqual], not earlier).
  int firstAfter(int t, {bool orEqual = false}) {
    var lo = 0, hi = at.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (at[mid] > t || orEqual && at[mid] == t) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  final byDay = [for (var i = 0; i < days; i++) <CalendarEvent>[]];
  for (final e in events) {
    final s = e.start.microsecondsSinceEpoch;
    final f = e.end.microsecondsSinceEpoch;
    // Day i overlaps when it ends after the start (s < at[i + 1]) and
    // begins before the end (at[i] < f).
    final from = math.max(firstAfter(s) - 1, 0);
    final to = math.min(firstAfter(f, orEqual: true), days);
    for (var i = from; i < to; i++) {
      byDay[i].add(e);
    }
    if (s == f) {
      final i = firstAfter(s, orEqual: true);
      if (i < days && e.start == midnights[i] && e.end == midnights[i]) {
        byDay[i].add(e);
      }
    }
  }
  return {
    for (var i = 0; i < days; i++)
      _key(midnights[i]): byDay[i]
        ..sort((a, b) {
          if (a.isAllDay != b.isAllDay) return a.isAllDay ? -1 : 1;
          return a.start.compareTo(b.start);
        }),
  };
}

/// Tells events apart, occurrences of a repeating one included.
String _eventKey(CalendarEvent e) =>
    '${e.id}@${e.start.millisecondsSinceEpoch}';

String _key(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

enum _ViewMode { week, month, year, notebook }

class WeekPlannerScreen extends StatefulWidget {
  const WeekPlannerScreen({
    super.key,
    required this.store,
    required this.notes,
    required this.dayColors,
  });

  final PlannerStore store;
  final Notes notes;
  final Map<String, int> dayColors;

  @override
  State<WeekPlannerScreen> createState() => _WeekPlannerScreenState();
}

class _WeekPlannerScreenState extends State<WeekPlannerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  _ViewMode _mode = _ViewMode.week;
  // The month layout: the top-bar button and settings change the same one.
  bool get _monthGrid => EffectsSettings.instance.monthGrid;
  late DateTime _monday = _mondayOf(AppClock.now());
  late DateTime _month = DateTime(AppClock.now().year, AppClock.now().month);

  final _calendar = CalendarService.instance;
  // Can change at runtime when a CalDAV account is added in settings.
  bool get _supported => _calendar.isAvailable;

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _hasAccess = false;
  Map<String, List<CalendarEvent>> _events = {};
  int _loadId = 0;

  /// Bumped whenever the pages may look different, so the page swiper builds
  /// them anew; not by a swipe to the next page, which only moves the open
  /// one along (the pages it has are still right, and building them all
  /// again just as one lands is a stutter on a phone).
  int _pagesRevision = 0;
  bool _pagesChanged = true;
  bool _onlyTurning = false;

  @override
  void setState(VoidCallback fn) {
    if (!_onlyTurning) _pagesChanged = true;
    super.setState(fn);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pagesChanged = true;
  }

  @override
  void didUpdateWidget(WeekPlannerScreen old) {
    super.didUpdateWidget(old);
    _pagesChanged = true;
  }

  @override
  void reassemble() {
    super.reassemble();
    _pagesChanged = true;
  }

  // An account that was signed out is signed in again (or removed): read the
  // calendar anew, which also sends what was made while it waited. (The
  // notice itself follows the accounts on its own, see SignedOutBanner.)
  bool _wasSignedOut = false;
  void _accountsChanged() {
    final now = _calendar.needsSignIn;
    final back = _wasSignedOut && !now;
    _wasSignedOut = now;
    if (back && mounted) _loadEvents();
  }

  late final AnimationController _turnCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );
  _Turn? _turning;
  DateTime _turnStarted = DateTime.now();
  // Size of the area the book is drawn in, measured while building.
  Size _bookArea = const Size(1000, 700);
  // The view the turn belongs to; zooming away from it drops the turn.
  _ViewMode _turnMode = _ViewMode.week;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
    _wasSignedOut = _calendar.needsSignIn;
    ProblemCenter.instance.retryCalendar = _retryNow;
    _scheduleMidnight();
    _calendar.accounts.addListener(_accountsChanged);
    // No permission prompt here: the welcome asks when the device calendar
    // is chosen, and "Connect calendar" is always in the header.
    _loadEvents(saved: true);
    _turnCtl.addListener(_curlProgress);
    EffectsSettings.instance.addListener(_effectsChanged);
    SyncEngine.instance.applied.addListener(_synced);
    CalendarOutbox.instance.sent.addListener(_outboxSent);
    Reminders.instance.opened.addListener(_reminderOpened);
    _detailsOpen.addListener(_reminderOpened);
    SyncEngine.instance.syncNow();
    // A computer may keep the app open for days: changes made elsewhere
    // (on a phone) show up without waiting for the window to be switched to.
    _refresh = Timer.periodic(const Duration(minutes: 5), (_) {
      // A desktop window that is shown but not focused is "inactive".
      final state = WidgetsBinding.instance.lifecycleState;
      if (mounted &&
          (state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive)) {
        _loadEvents();
      }
    });
    // The app may have been opened from a reminder before this page was up.
    WidgetsBinding.instance.addPostFrameCallback((_) => _reminderOpened());
  }

  /// A reminder notification was tapped: open the week of its event, over
  /// whatever else is open (settings, say). An event being edited stays,
  /// though; the week opens once it is closed.
  void _reminderOpened() {
    final d = Reminders.instance.opened.value;
    if (d == null || !mounted || _detailsOpen.value > 0) return;
    Reminders.instance.opened.value = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    _scaffoldKey.currentState?.closeDrawer();
    _setWeek(_mondayOf(d));
  }

  /// Changes made offline reached the calendar (or were refused): show the
  /// calendar as it really is now, and say what didn't make it.
  void _outboxSent() {
    if (!mounted) return;
    _loadEvents();
  }

  /// Runs a calendar change and says so when it could only be saved on the
  /// device for now.
  Future<T> _queuedNote<T>(Future<T> Function() change) async {
    final before = CalendarOutbox.instance.queued.value;
    final r = await change();
    if (mounted && CalendarOutbox.instance.queued.value > before) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr(
              "You're offline. The change is saved on this device "
              'and will be sent to the calendar when the connection is back.',
            ),
          ),
        ),
      );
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
    HardwareKeyboard.instance.removeHandler(_onKey);
    _calendar.accounts.removeListener(_accountsChanged);
    EffectsSettings.instance.removeListener(_effectsChanged);
    SyncEngine.instance.applied.removeListener(_synced);
    CalendarOutbox.instance.sent.removeListener(_outboxSent);
    Reminders.instance.opened.removeListener(_reminderOpened);
    _detailsOpen.removeListener(_reminderOpened);
    _soon?.cancel();
    _refresh?.cancel();
    _retryTimer?.cancel();
    _midnight?.cancel();
    if (ProblemCenter.instance.retryCalendar == _retryNow) {
      ProblemCenter.instance.retryCalendar = null;
    }
    _turnCtl.dispose();
    _titleFade.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Pick up edits made in the system calendar app.
    if (state == AppLifecycleState.resumed) {
      _dayChanged();
      _scheduleMidnight();
      _failedReads = 0;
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

  void _effectsChanged() {
    if (mounted) setState(() {});
  }

  /// First day shown and number of days, for the current view.
  /// How many weeks, months or years either side of the open one have their
  /// events loaded, so pages slid in already have them. Grows while a drag
  /// goes further; back to [_baseReach] once a page is open.
  int _reach = _baseReach;
  static const _baseReach = 2;

  (DateTime, int) get _range => switch (_mode) {
    // The weeks either side too, so one swiped in already has its events.
    _ViewMode.week || _ViewMode.notebook => (
      DateTime(_monday.year, _monday.month, _monday.day - 7 * _reach),
      7 * (2 * _reach + 1),
    ),
    _ViewMode.month =>
      _slides
          ? (
              DateTime(_month.year, _month.month - _reach),
              calendarDaysBetween(
                DateTime(_month.year, _month.month - _reach),
                DateTime(_month.year, _month.month + _reach + 1),
              ),
            )
          : (_month, DateTime(_month.year, _month.month + 1, 0).day),
    _ViewMode.year =>
      _slides
          ? (
              DateTime(_month.year - 1),
              calendarDaysBetween(DateTime(_month.year - 1), DateTime(_month.year + 2)),
            )
          : (
              DateTime(_month.year),
              calendarDaysBetween(DateTime(_month.year), DateTime(_month.year + 1)),
            ),
  };

  /// Loads the events of the current range. With [saved], what the device
  /// has kept from the online accounts is shown first, so a page opened or
  /// slid in has its events at once instead of after the server answers.
  /// (Not after a change was made here: the saved copy doesn't have it yet.)
  Future<void> _loadEvents({
    bool requestAccess = false,
    bool saved = false,
  }) async {
    if (!_supported) return;
    final id = ++_loadId;
    final (first, days) = _range;
    final last = DateTime(first.year, first.month, first.day + days);
    try {
      final granted = await _calendar.ensureAccess(prompt: requestAccess);
      if (granted && saved) {
        final kept = await _calendar.savedEvents(first, last);
        if (kept != null && mounted && id == _loadId) {
          // Only days with nothing yet: what the server told us this
          // session is newer than the copy kept on the device.
          final grouped = {
            for (final e in _groupByDay(first, days, kept).entries)
              if (!_events.containsKey(e.key)) e.key: e.value,
          };
          if (granted != _hasAccess || grouped.isNotEmpty) {
            setState(() {
              _hasAccess = granted;
              _events = {..._events, ...grouped};
            });
          }
        }
      }
      final read = granted
          ? await _calendar.readEvents(first, last)
          : (events: const <CalendarEvent>[], problem: null);
      if (!mounted || id != _loadId) return; // superseded by a newer load
      final events = read.events;
      final problem = read.problem;
      if (problem == null) {
        _readWorked();
      } else {
        _readFailed(Problem(
          id: 'calendar-read',
          source: 'calendar',
          message: tr('Calendar problem: {error}', {'error': problem}),
          detail: problem,
        ));
      }
      final grouped = _groupByDay(first, days, events);
      // Nothing new (the usual case after a swipe): leave the pages alone
      // rather than rebuild them all just as the next swipe may begin.
      if (granted == _hasAccess && _sameEvents(grouped)) return;
      setState(() {
        _hasAccess = granted;
        _events = grouped;
      });
    } catch (e) {
      debugPrint('Failed to load calendar events: $e');
      // The events already on the page stay; she is told it is out of date.
      if (mounted && id == _loadId) {
        _readFailed(Problem(
          id: 'calendar-read',
          source: 'calendar',
          message: tr('The calendar could not be read. Showing the events saved on this device.'),
          detail: '$e',
        ));
      }
    }
  }

  // After a failed read: tried again soon, then less and less often, until
  // the 5-minute timer is all that is left.
  static const _backoff = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
  ];
  int _failedReads = 0;
  Timer? _retryTimer;

  void _readWorked() {
    _failedReads = 0;
    _retryTimer?.cancel();
    ProblemCenter.instance.clear('calendar-read');
  }

  void _readFailed(Problem p) {
    ProblemCenter.instance.report(p);
    if (_failedReads < _backoff.length) {
      _retryTimer?.cancel();
      _retryTimer = Timer(_backoff[_failedReads], () {
        if (mounted) _loadEvents();
      });
    }
    _failedReads++;
  }

  /// The button on a calendar problem.
  Future<void> _retryNow() async {
    _failedReads = 0;
    await _loadEvents();
  }

  // --- "Today" moves on while the app stays open -------------------------------
  Timer? _midnight;
  late DateTime _today = _dateOnly(AppClock.now());
  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = AppClock.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    // A little after midnight, so the clock has certainly moved on.
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () {
      _dayChanged();
      _scheduleMidnight();
    });
  }

  /// A new day has begun (or the app is back after one): move "this week"
  /// along if she was on it, and let the today marker follow.
  void _dayChanged() {
    if (!mounted) return;
    final now = _dateOnly(AppClock.now());
    if (now == _today) return;
    final wasThisWeek = _monday == _mondayOf(_today);
    final wasThisMonth = _month == DateTime(_today.year, _today.month);
    _today = now;
    setState(() {
      if (wasThisWeek) _monday = _mondayOf(now);
      if (wasThisMonth) _month = DateTime(now.year, now.month);
    });
    _loadEvents();
  }

  /// Whether every day in [fresh] already shows just these events.
  bool _sameEvents(Map<String, List<CalendarEvent>> fresh) {
    for (final MapEntry(:key, value: b) in fresh.entries) {
      final a = _events[key];
      if (a == null || a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_sameEvent(a[i], b[i])) return false;
      }
    }
    return true;
  }

  static bool _sameEvent(CalendarEvent a, CalendarEvent b) =>
      identical(a, b) ||
      a.id == b.id &&
          a.calendarId == b.calendarId &&
          a.title == b.title &&
          a.start == b.start &&
          a.end == b.end &&
          a.isAllDay == b.isAllDay &&
          a.description == b.description &&
          a.location == b.location &&
          a.recurring == b.recurring &&
          a.canChangeRepeat == b.canChangeRepeat &&
          a.canChangeOccurrence == b.canChangeOccurrence &&
          listEquals(a.attendees, b.attendees) &&
          mapEquals(a.extras.toJson(), b.extras.toJson());

  /// The events of each day from [first] on, for [days] days: those
  /// overlapping the day, plus zero-length ones at its very start; all-day
  /// ones first, then by start.
  ///
  /// Each event goes straight to the days it covers (found by binary search
  /// among the midnights), rather than every day sifting through every
  /// event: a year view has over a thousand days.
  Map<String, List<CalendarEvent>> _groupByDay(
    DateTime first,
    int days,
    List<CalendarEvent> events,
  ) =>
      groupEventsByDay(first, days, events);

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
    EventExtras extras = const EventExtras(),
  }) async {
    final id = await _queuedNote(
      () => _calendar.createEvent(
        calendarId: calendarId,
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description,
        location: location,
        attendees: attendees,
        extras: extras,
      ),
    );
    await _loadEvents();
    _reloadSoon();
    _sayIfHidden(id, calendarId);
  }

  /// A new event in a calendar switched off on this device would just
  /// vanish: say where it went, and offer to show that calendar.
  Future<void> _sayIfHidden(String eventId, String? calendarId) async {
    final cal = await _calendar.hiddenCalendarOf(
      eventId,
      calendarId: calendarId,
    );
    if (cal == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(
          tr('Saved in "{calendar}", which is switched off on this device.', {
            'calendar': _calendar.calendarName(cal) ?? cal,
          }),
        ),
        action: SnackBarAction(
          label: tr('Show it'),
          onPressed: () async {
            await _calendar.setCalendarVisible(cal, true);
            _loadEvents();
          },
        ),
      ),
    );
  }

  Timer? _soon;
  Timer? _refresh;

  /// The system calendar can take a moment to list a new event (Android
  /// expands instances in the background), so look once more shortly after.
  void _reloadSoon() {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) _loadEvents();
    });
  }

  /// A two-page spread, or the turning leaf while a page is being turned.
  Widget _spreadOrTurn(
    (Widget, Widget) Function() pages, {
    Widget? phoneChild,
  }) {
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

  void _openWeekOf(DateTime d) => _setWeek(_mondayOf(d));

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

  /// Opens the details sheet for [event] and applies the result.
  Future<void> _editEvent(CalendarEvent event) async {
    final result = await _eventDetailsSheet(
      context,
      original: event,
      draft: event,
    );
    if (result == null || !mounted) return;
    await _applyEditShowingErrors(event, result);
  }

  /// [_applyEdit] for callers with no editor of their own to keep open: a
  /// failure is said at once, with "Try again" that sends the same edit
  /// (all its fields are kept in [result]).
  Future<void> _applyEditShowingErrors(CalendarEvent event, EventEdit result) async {
    try {
      await _applyEdit(event, result);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Could not change event: {error}', {'error': err})),
          duration: const Duration(seconds: 10),
          // After a half-done move the same edit would make a third copy.
          action: err is MoveIncompleteException
              ? null
              : SnackBarAction(
                  label: tr('Try again'),
                  onPressed: () => _applyEditShowingErrors(event, result)),
        ),
      );
    }
  }

  /// Saves [result] (from the details sheet or an edited line) to [event].
  /// Throws when it can't: the editor that asked keeps what she typed and
  /// offers to try again.
  Future<void> _applyEdit(CalendarEvent event, EventEdit result) async {
    await _queuedNote(
      () => result.delete
          ? _calendar.deleteEvent(event)
          : _calendar.updateEvent(
              event,
              title: result.title,
              start: result.start,
              end: result.end,
              isAllDay: result.isAllDay,
              description: result.description,
              location: result.location,
              attendees: result.attendees,
              extras: result.extras,
              calendarId: result.calendarId,
            ),
    );
    await _loadEvents();
    _reloadSoon();
  }

  Future<void> _openSettings() async {
    Navigator.of(context).pop(); // close the drawer
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
    // Calendar visibility may have changed.
    _loadEvents();
    // So may the default month layout.
    if (mounted) setState(() {});
  }

  bool get _phone => MediaQuery.sizeOf(context).width < 600;

  /// Whether pages slide sideways (always on phones, by choice elsewhere)
  /// rather than curl over.
  bool get _slides => _phone || EffectsSettings.instance.pageSlide;

  /// The two-page spread, or the single page on a phone, framed as shown.
  Widget _framed(
    Widget single,
    (Widget, Widget) Function() pages, {
    PageArt? art,
  }) {
    Widget book;
    if (_phone) {
      book = single;
    } else {
      final (left, right) = pages();
      book = _Book(left: left, right: right);
    }
    return PageThemeScope(art: art, child: book);
  }

  /// The week starting [monday], one page on a phone, a spread elsewhere.
  Widget _weekPage(DateTime monday) {
    if (_phone) return _phoneWeek(monday);
    final s = [for (var i = 0; i < 8; i++) _section(i, monday)];
    return PageThemeScope(
      art: _weekArt(monday),
      child: _Book(
        left: _Page(sections: s.sublist(0, 4), notes: _notes),
        right: _Page(sections: s.sublist(4, 8), notes: _notes),
      ),
    );
  }

  void _setWeek(DateTime monday) {
    setState(() {
      // The days already loaded stay until the new ones come (they are kept
      // by date, so they hold in any view): a page opened doesn't blink
      // empty.
      _mode = _ViewMode.week;
      _monday = monday;
    });
    _loadEvents(saved: true);
  }

  void _setMonth(DateTime month) {
    setState(() {
      _mode = _ViewMode.month;
      _month = DateTime(month.year, month.month);
    });
    _loadEvents(saved: true);
  }

  void _setYear(int year) {
    setState(() {
      _mode = _ViewMode.year;
      _month = DateTime(year, _month.month);
    });
    _loadEvents(saved: true);
  }

  /// Arrow keys: left / right turn the page, up / down zoom out / in.
  /// Ignored while typing, or while another page (settings, a dialog) is on top.
  bool _onKey(KeyEvent e) => _arrowKey(e, act: true);

  /// Whether [e] is one of ours; with [act], also does it. The focus tree
  /// asks without acting (see the Focus around the body) just to swallow the
  /// key, so Flutter doesn't also walk the focus along the top bar.
  bool _arrowKey(KeyEvent e, {required bool act}) {
    if (e is KeyUpEvent || !mounted) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        (focus.widget is EditableText ||
            focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    final k = HardwareKeyboard.instance;
    if (k.isControlPressed || k.isMetaPressed || k.isAltPressed) return false;
    final key = e.logicalKey;
    if (!act) {
      return key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _shift(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _shift(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _zoomOut();
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _zoomIn();
    } else {
      return false;
    }
    return true;
  }

  /// Pinch / scroll out: week -> month -> year.
  void _zoomOut() {
    // Pinching a photo smaller is not a request for the month.
    if (PhotoBook.instance.touched) return;
    switch (_mode) {
      case _ViewMode.week:
        _setMonth(DateTime(_monday.year, _monday.month, _monday.day + 3));
      case _ViewMode.month:
        _setYear(_month.year);
      case _ViewMode.year || _ViewMode.notebook:
        break;
    }
  }

  /// Pinch / scroll in: year -> month -> week.
  void _zoomIn() {
    if (PhotoBook.instance.touched) return;
    switch (_mode) {
      case _ViewMode.year:
        _setMonth(_month);
      case _ViewMode.month:
        _setWeek(_weekOfMonth(_month));
      case _ViewMode.week || _ViewMode.notebook:
        break;
    }
  }

  /// The week to open from [month]: the one left open if it is in that
  /// month (by its Thursday), else today's in the current month, else the
  /// one holding its first day.
  DateTime _weekOfMonth(DateTime month) {
    final thursday = DateTime(_monday.year, _monday.month, _monday.day + 3);
    if (thursday.year == month.year && thursday.month == month.month) {
      return _monday;
    }
    final now = AppClock.now();
    final inMonth = now.year == month.year && now.month == month.month;
    return _mondayOf(inMonth ? now : month);
  }

  /// The two pages of the current spread, or null where there is only one
  /// (phones) and so nothing to turn.
  (Widget, Widget)? _currentPages() {
    if (_slides || _mode == _ViewMode.notebook) return null;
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

  _MonthSpread _monthSpread([DateTime? month]) => _MonthSpread(
    month: month ?? _month,
    events: _events,
    notes: _notes,
    dayColors: _dayColors,
    // Tapping a day lists its events (each editable, with an "open
    // week" option); long-press colours it.
    onDayTap: _yearDayTap,
    onDayStyle: _styleDay,
    onEventTap: _editEvent,
    grid: _monthGrid,
  );

  _YearSpread _yearSpread([int? year]) => _YearSpread(
    year: year ?? _month.year,
    events: _events,
    dayColors: _dayColors,
    onDayTap: _yearDayTap,
    onMonthTap: _setMonth,
  );

  /// Runs [change] (which moves to another week, month or year), curling the
  /// page over when the effect is on and the screen shows two pages.
  void _turnWith(int dir, VoidCallback change) {
    // A turn that has run far past its length is stuck (say its photo never
    // came back): drop it rather than refuse every turn after it.
    if (_turning != null &&
        DateTime.now().difference(_turnStarted) > const Duration(seconds: 4)) {
      _turnCtl.stop();
      _turning = null;
      _titleFade.value = null;
    }
    if (_turning != null) return;
    _turnStarted = DateTime.now();
    PaperSounds.instance.pageTurn();
    final old = EffectsSettings.instance.pageTurn ? _currentPages() : null;
    final from = _title;
    if (old != null) {
      _turning = _Turn(dir, old.$1, old.$2);
      _turnMode = _mode;
    }
    change();
    if (old != null && EffectsSettings.instance.titleFade) {
      // Still the old title until the leaf is photographed and starts to turn.
      _turnFromTitle = from;
      _titleFade.value = _TitleFade(from, _title, 0, _title);
    }
  }

  /// Moves to another week with a page-turn animation.
  void _flipTo(DateTime monday) {
    if (monday == _monday) return;
    _turnWith(monday.isAfter(_monday) ? 1 : -1, () => _setWeek(monday));
  }

  /// Runs the turn once the leaf has been photographed.
  void _startTurn() {
    _turnCtl.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      setState(() => _turning = null);
      // Swiped again while it turned: turn on, one leaf at a time.
      final more = _turnMode == _mode ? _queued.sign : 0;
      _queued = more == 0 ? 0 : _queued - more;
      // A frame later: the finished leaf must go before the next is
      // photographed.
      if (more != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _shift(more);
        });
      }
    });
  }

  /// Turns asked for while a leaf was still turning (negative: back).
  int _queued = 0;

  final _notesKey = GlobalKey<NotesPagesViewState>();

  /// Swiping a two-page spread sideways turns it, as the arrows do (the
  /// curl shows when it is on): a flick, or a slower drag over a quarter of
  /// the book.
  Widget _swipeToTurn(Widget child) => _SwipeLayer(
    onStart: (_) => _swipeDx = 0,
    onUpdate: (d) => _swipeDx += d.primaryDelta ?? 0,
    onEnd: (d) {
      final v = d.primaryVelocity ?? 0;
      final far = _bookArea.width / 4;
      if (v < -300 || (v <= 300 && _swipeDx < -far)) _shift(1);
      if (v > 300 || (v >= -300 && _swipeDx > far)) _shift(-1);
    },
    child: child,
  );

  /// How far the finger has gone sideways in the swipe under way.
  double _swipeDx = 0;

  void _shift(int dir) => _mode == _ViewMode.notebook
      ? _notesKey.currentState?.shift(dir)
      : _slides && _mode != _ViewMode.notebook
      ? _shiftPage(dir)
      : _turning != null &&
            DateTime.now().difference(_turnStarted) < const Duration(seconds: 4)
      ? _queued += dir
      : _mode == _ViewMode.week
      ? _flipTo(DateTime(_monday.year, _monday.month, _monday.day + 7 * dir))
      : _mode == _ViewMode.month
      ? _turnWith(
          dir,
          () => _setMonth(DateTime(_month.year, _month.month + dir)),
        )
      : _turnWith(dir, () => _setYear(_month.year + dir));

  /// Phone: the whole week is one page, so step a week, sliding it over.
  void _shiftPage(int dir) {
    final swiper = _swiperKeyFor(_mode, _monthGrid)?.currentState;
    if (swiper != null) return swiper.turn(dir);
    _swiped(dir);
  }

  /// One per view, as two can be on screen while one fades into the other.
  final _swiperKeys = {
    _ViewMode.week: GlobalKey<_PageSwiperState>(),
    _ViewMode.month: GlobalKey<_PageSwiperState>(),
    _ViewMode.year: GlobalKey<_PageSwiperState>(),
  };
  // The month grid and the month list fade into each other too.
  final _gridSwiperKey = GlobalKey<_PageSwiperState>();

  GlobalKey<_PageSwiperState>? _swiperKeyFor(_ViewMode m, bool grid) =>
      m == _ViewMode.month && grid ? _gridSwiperKey : _swiperKeys[m];

  /// Phone: the week, month or year [dir] away has been swiped (or slid) in.
  void _swiped(int dir) {
    _reach = _baseReach;
    PaperSounds.instance.pageTurn();
    FocusManager.instance.primaryFocus?.unfocus();
    _onlyTurning = true;
    try {
      _turnBy(dir);
    } finally {
      _onlyTurning = false;
    }
  }

  void _turnBy(int dir) {
    switch (_mode) {
      case _ViewMode.month:
        _setMonth(DateTime(_month.year, _month.month + dir));
      case _ViewMode.year:
        _setYear(_month.year + dir);
      default:
        _setWeek(DateTime(_monday.year, _monday.month, _monday.day + 7 * dir));
    }
  }

  /// Phone: the page of the week starting [monday], in its frame.
  Widget _phoneWeek(DateTime monday) => PageThemeScope(
    art: _weekArt(monday),
    child: _BookFrame(
      child: _Page(
        sections: [for (var i = 0; i < 8; i++) _section(i, monday)],
        notes: _notes,
        weighted: true,
      ),
    ),
  );

  /// Not offered in the notes, whose pages have no date.
  void _goToToday() {
    if (_mode == _ViewMode.month) return _setMonth(AppClock.now());
    if (_mode == _ViewMode.year) {
      _month = DateTime(AppClock.now().year, AppClock.now().month);
      return _setYear(AppClock.now().year);
    }
    final now = AppClock.now();
    if (_phone) {
      _setWeek(_mondayOf(now));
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
      // From a month or year, the week zooming in would open; from the
      // notes, the week left open.
      _setWeek(_mode == _ViewMode.notebook ? _monday : _weekOfMonth(_month));
    } else if (mode == _ViewMode.year) {
      _setYear(
        _mode == _ViewMode.month
            ? _month.year
            : DateTime(_monday.year, _monday.month, _monday.day + 3).year,
      );
    } else {
      // From the year, the month the zoom would open; else the month holding
      // the week left open (by its Thursday).
      _setMonth(
        _mode == _ViewMode.year
            ? _month
            : DateTime(_monday.year, _monday.month, _monday.day + 3),
      );
    }
  }

  /// The picture the open week or month wears, if any.
  PageArt? get _themeArt => _artAt(0);

  /// The picture of the page [n] steps from the open one in the current view.
  PageArt? _artAt(int n) => switch (_mode) {
    _ViewMode.week => _weekArt(
      DateTime(_monday.year, _monday.month, _monday.day + 7 * n),
    ),
    _ViewMode.month => ThemeBook.instance.resolve([
      monthScope(_month.year, _month.month + n),
    ]),
    _ViewMode.year => ThemeBook.instance.resolve([yearScope(_month.year + n)]),
    _ViewMode.notebook => ThemeBook.instance.resolve([notesScope]),
  };

  PageArt? _weekArt(DateTime monday) =>
      ThemeBook.instance.resolve([weekScope(monday), monthScopeOfWeek(monday)]);

  String get _title => _titleAt(0);

  /// The title of the page [steps] weeks, months or years from the open one.
  String _titleAt(int steps) {
    if (_mode == _ViewMode.notebook) return tr('Notes');
    if (_mode == _ViewMode.year) return '${_month.year + steps}';
    if (_mode == _ViewMode.month) {
      final m = DateTime(_month.year, _month.month + steps);
      return '${monthNames[m.month - 1]} ${m.year}';
    }
    final monday = DateTime(
      _monday.year,
      _monday.month,
      _monday.day + 7 * steps,
    );
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    final start = monthDay(monday);
    final end = sunday.month == monday.month
        ? '${sunday.day}${L10n.isGerman ? '.' : ''}'
        : monthDay(sunday);
    return '$start – $end, ${sunday.year}';
  }

  /// How far the title is between two pages while one is turning or sliding
  /// in; null at rest.
  final _titleFade = ValueNotifier<_TitleFade?>(null);

  /// The pages have slid so that [t] (0..1) of the way from the page [at]
  /// steps away to the one after it is showing.
  void _slideProgress(int at, double t) {
    // Nearly past the pages with events loaded: load further on. (Years
    // each hold so much that one either side is plenty.)
    final far = math.max(at.abs(), (at + 1).abs());
    // The page beyond those in view is built ahead too, so it counts. (Not
    // one more: then every swipe loaded, and redrew every page mid-slide.)
    if (_mode != _ViewMode.year && far + 1 > _reach) {
      // Well ahead, so a long drag loads (and redraws) only now and then.
      _reach = far + 5;
      _loadEvents(saved: true);
    }
    _titleFade.value =
        (at == 0 && t < 0.002) || !EffectsSettings.instance.titleFade
        ? null
        : _TitleFade(_titleAt(at), _titleAt(at + 1), t, _title);
  }

  /// The title the open spread had when its leaf started to turn.
  String? _turnFromTitle;

  void _curlProgress() {
    final from = _turnFromTitle;
    final v = _turnCtl.value;
    if (_turning == null ||
        from == null ||
        v >= 1 ||
        !EffectsSettings.instance.titleFade) {
      _titleFade.value = null;
      return;
    }
    // The same curve the leaf is drawn with.
    _titleFade.value = _TitleFade(
      from,
      _title,
      Curves.easeInOut.transform(v),
      _title,
    );
  }

  /// Day [i] (0 = Monday) of the week starting [week] (the open one if
  /// null), or its extra notes for 7.
  Section _section(int i, [DateTime? week]) {
    final monday = week ?? _monday;
    if (i < 7) {
      final date = DateTime(monday.year, monday.month, monday.day + i);
      return Section(
        storageKey: _key(date),
        events: _events[_key(date)] ?? const [],
        title: dayNames[i],
        dateLabel: '${date.day}',
        isToday: _key(date) == _key(AppClock.now()),
        isWeekend: i >= 5,
        color: _dayColors[_key(date)],
        onStyle: () => _styleDay(date),
        date: date,
        // Always shown; on platforms without a calendar backend, saving
        // reports "No calendar is available" instead of hiding the UI.
        onCreateEvent:
            ({
              required title,
              required start,
              required end,
              required isAllDay,
              required attendees,
              calendarId,
              description,
              location,
              extras = const EventExtras(),
            }) => addEvent(
              title: title,
              start: start,
              end: end,
              isAllDay: isAllDay,
              attendees: attendees,
              calendarId: calendarId,
              description: description,
              location: location,
              extras: extras,
            ),
        onEventSave: _applyEdit,
        onAddPhoto: () => addPhotoTo(context, _key(date)),
      );
    }
    return Section(
      storageKey: 'notes-${_key(monday)}',
      title: tr('EXTRA NOTES'),
      onAddPhoto: () => addPhotoTo(context, 'notes-${_key(monday)}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_pagesChanged) _pagesRevision++;
    _pagesChanged = false;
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
        onTheme: () {
          Navigator.of(context).pop(); // close the drawer
          _openThemeSheet();
        },
        onExport: () {
          Navigator.of(context).pop(); // close the drawer
          _exportPdf();
        },
        // On phones the header has no room for these, so they live here.
        phoneActions: _phone
            ? _PhoneActions(
                onToday: _mode == _ViewMode.notebook
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        _goToToday();
                      },
                onSync: () {
                  Navigator.of(context).pop();
                  _loadEvents();
                  SyncEngine.instance.syncNow();
                },
                onFilterChanged: _loadEvents,
                onConnect: _supported && !_hasAccess
                    ? () {
                        Navigator.of(context).pop();
                        _loadEvents(requestAccess: true);
                      }
                    : null,
              )
            : null,
      ),
      body: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) => _arrowKey(e, act: false)
            ? KeyEventResult.handled
            : KeyEventResult.ignored,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _Header(
                  title: _title,
                  fade: _titleFade,
                  onMenu: () => _scaffoldKey.currentState?.openDrawer(),
                  onPrev: () => _shift(-1),
                  onNext: () => _shift(1),
                  compact: _phone,
                  onToday: _mode == _ViewMode.notebook ? null : _goToToday,
                  onSync: () {
                    _loadEvents();
                    SyncEngine.instance.syncNow();
                  },
                  onFilterChanged: _loadEvents,
                  onConnect: _supported && !_hasAccess
                      ? () => _loadEvents(requestAccess: true)
                      : null,
                  showPen:
                      _mode == _ViewMode.week || _mode == _ViewMode.notebook,
                  monthGrid: _mode == _ViewMode.month ? _monthGrid : null,
                  onToggleGrid: () {
                    EffectsSettings.instance.setMonthGrid(!_monthGrid);
                    setState(() {});
                  },
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 250),
                  child: _mode == _ViewMode.week || _mode == _ViewMode.notebook
                      ? const _InkToolbar()
                      : const SizedBox(width: double.infinity),
                ),
                const SignedOutBanner(),
                const StatusLine(),
                const SizedBox(height: 12),
                Expanded(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      ThemeBook.instance,
                      EffectsSettings.instance,
                    ]),
                    builder: (context, book) =>
                        PageThemeScope(art: _themeArt, child: book!),
                    child: LayoutBuilder(
                      builder: (context, box) {
                        _bookArea = box
                            .biggest; // the PDF export lays pages out to match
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
                                scale: Tween(
                                  begin: 0.97,
                                  end: 1.0,
                                ).animate(anim),
                                child: child,
                              ),
                            ),
                            child: KeyedSubtree(
                              key: ValueKey((_mode, _monthGrid)),
                              child: _mode == _ViewMode.notebook
                                  ? NotesPagesView(
                                      key: _notesKey,
                                      notes: _notes,
                                    )
                                  : _mode == _ViewMode.year
                                  ? _slides
                                        ? _PageSwiper(
                                            key: _swiperKeys[_ViewMode.year],
                                            idAt: (n) => _month.year + n,
                                            page: (n) => _framed(
                                              _yearSpread(_month.year + n),
                                              _yearSpread(_month.year + n)
                                                  .pages,
                                              art: _artAt(n),
                                            ),
                                            onTurn: _swiped,
                                            onProgress: _slideProgress,
                                            revision: _pagesRevision,
                                          )
                                        : _swipeToTurn(
                                            _spreadOrTurn(
                                              _yearSpread().pages,
                                              phoneChild: _yearSpread(),
                                            ),
                                          )
                                  : _mode == _ViewMode.month
                                  ? _slides
                                        ? _PageSwiper(
                                            key: _swiperKeyFor(_ViewMode.month, _monthGrid),
                                            idAt: (n) => DateTime(
                                              _month.year,
                                              _month.month + n,
                                            ),
                                            page: (n) {
                                              final m = _monthSpread(
                                                DateTime(
                                                  _month.year,
                                                  _month.month + n,
                                                ),
                                              );
                                              return _framed(m, m.pages, art: _artAt(n));
                                            },
                                            onTurn: _swiped,
                                            onProgress: _slideProgress,
                                            revision: _pagesRevision,
                                          )
                                        : _swipeToTurn(
                                            _spreadOrTurn(
                                              _monthSpread().pages,
                                              phoneChild: _monthSpread(),
                                            ),
                                          )
                                  : _slides
                                  ? _PageSwiper(
                                      key: _swiperKeys[_ViewMode.week],
                                      idAt: (n) => DateTime(
                                        _monday.year,
                                        _monday.month,
                                        _monday.day + 7 * n,
                                      ),
                                      page: (n) => _weekPage(
                                        DateTime(
                                          _monday.year,
                                          _monday.month,
                                          _monday.day + 7 * n,
                                        ),
                                      ),
                                      onTurn: _swiped,
                                      onProgress: _slideProgress,
                                      revision: _pagesRevision,
                                    )
                                  : _swipeToTurn(
                                          _turning == null || _turnMode != _mode
                                          ? _Book(
                                              // Left page: Mon–Thu. Right: Fri–Sun + notes.
                                              left: _Page(
                                                sections: sections.sublist(
                                                  0,
                                                  4,
                                                ),
                                                notes: _notes,
                                              ),
                                              right: _Page(
                                                sections: sections.sublist(
                                                  4,
                                                  8,
                                                ),
                                                notes: _notes,
                                              ),
                                            )
                                          : _TurningBook(
                                              animation: _turnCtl,
                                              onReady: _startTurn,
                                              turn: _turning!,
                                              newLeft: _Page(
                                                sections: sections.sublist(
                                                  0,
                                                  4,
                                                ),
                                                notes: _notes,
                                              ),
                                              newRight: _Page(
                                                sections: sections.sublist(
                                                  4,
                                                  8,
                                                ),
                                                notes: _notes,
                                              ),
                                            ),
                                    ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Header actions that move into the drawer on phones.
class _PhoneActions {
  const _PhoneActions({
    required this.onToday,
    required this.onSync,
    required this.onFilterChanged,
    this.onConnect,
  });
  final VoidCallback onSync, onFilterChanged;

  /// Null in the notes, which have no today.
  final VoidCallback? onToday;
  final VoidCallback? onConnect;
}

class _MenuDrawer extends StatelessWidget {
  const _MenuDrawer({
    required this.mode,
    required this.onSelectMode,
    required this.onSettings,
    required this.onExport,
    this.onTheme,
    this.phoneActions,
  });

  final VoidCallback onExport;
  final _PhoneActions? phoneActions;

  /// Opens the page picture of the open week, month, year or notes.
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
              padding: const EdgeInsets.fromLTRB(24, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Calendar'),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w300,
                        color: _inkColor,
                      ),
                    ),
                  ),
                  if (phoneActions case final a?) ...[
                    if (a.onToday case final onToday?)
                      IconButton(
                        tooltip: tr('Today'),
                        icon: Icon(Icons.today_outlined, color: _inkColor),
                        onPressed: onToday,
                      ),
                    Builder(
                      builder: (context) => IconButton(
                        tooltip: tr('Calendars'),
                        icon: Icon(Icons.filter_list, color: _inkColor),
                        onPressed: () =>
                            _CalendarFilter.pick(context, a.onFilterChanged),
                      ),
                    ),
                    ListenableBuilder(
                      listenable: SyncEngine.instance,
                      builder: (context, _) {
                        final sync = SyncEngine.instance;
                        // As the header's: turning while it syncs.
                        return IconButton(
                          tooltip: sync.error ?? tr('Sync now'),
                          icon: sync.running
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _inkColor,
                                  ),
                                )
                              : Icon(
                                  sync.error != null
                                      ? Icons.sync_problem
                                      : Icons.sync,
                                  color: sync.error != null
                                      ? Theme.of(context).colorScheme.error
                                      : _inkColor,
                                ),
                          onPressed: sync.running
                              ? null
                              : () => _syncPressed(context, sync.error, a.onSync),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (phoneActions?.onConnect case final connect?)
              ListTile(
                leading: Icon(Icons.link, color: _inkColor),
                title: Text(tr('Connect calendar')),
                onTap: connect,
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
              leading: Icon(
                Icons.calendar_view_month_outlined,
                color: _inkColor,
              ),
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

/// The title the page was left with, the one it is going to, and how far
/// across (0..1) the page is.
class _TitleFade {
  const _TitleFade(this.from, this.to, this.t, this.open);
  final String from, to;
  final double t;

  /// The title of the open page when this was worked out.
  final String open;
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.fade,
    required this.onMenu,
    required this.onPrev,
    required this.onNext,
    required this.onToday,
    required this.onSync,
    required this.onFilterChanged,
    this.onConnect,
    this.showPen = false,
    this.compact = false,
    this.monthGrid,
    this.onToggleGrid,
  });

  /// In the month view: whether it shows as a grid (null elsewhere, which
  /// hides the layout button).
  final bool? monthGrid;
  final VoidCallback? onToggleGrid;

  /// Phones: Today, sync, filter and connect live in the drawer instead.
  final bool compact;

  /// Whether to offer the handwriting pen button.
  final bool showPen;

  final String title;

  /// Where the title is between two pages while one turns or slides in.
  final ValueListenable<_TitleFade?> fade;
  final VoidCallback onMenu, onPrev, onNext, onSync, onFilterChanged;

  /// Null in the notes, which have no today.
  final VoidCallback? onToday;

  /// Non-null when the device calendar is available but not yet connected.
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
          tooltip: tr('Menu'),
          onPressed: onMenu,
          icon: Icon(Icons.menu, color: _inkColor),
        ),
        const SizedBox(width: 4),
        // All the room the buttons leave (a Flexible beside a Spacer would
        // only ever get half of it).
        Expanded(
          child: GestureDetector(
            onLongPress: onToday, // a quick way back to today on phones
            // While a page turns or slides in, the old title fades out and
            // the new one in, exactly as far as the page has gone.
            child: ValueListenableBuilder<_TitleFade?>(
              valueListenable: fade,
              builder: (context, f, _) {
                Widget text(String t, double opacity) => Opacity(
                  opacity: opacity,
                  child: Text(
                    t,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _inkColor,
                      fontSize: 20,
                      fontWeight: FontWeight.w300,
                    ),
                  ),
                );
                // A fade left over from a turn that never ran does not count.
                if (f == null || f.open != title) {
                  return text(title, 1);
                }
                return Stack(
                  alignment: Alignment.centerLeft,
                  children: [text(f.from, 1 - f.t), text(f.to, f.t)],
                );
              },
            ),
          ),
        ),
        if (!compact && onConnect != null)
          TextButton(
            onPressed: onConnect,
            child: Text(
              tr('Connect calendar'),
              style: TextStyle(color: _mutedColor),
            ),
          ),
        if (!compact) ...[
          if (onToday != null)
            TextButton(
              onPressed: onToday,
              child: Text(tr('Today'), style: TextStyle(color: _mutedColor)),
            ),
          _CalendarFilter(onChanged: onFilterChanged),
          ListenableBuilder(
            listenable: SyncEngine.instance,
            builder: (context, _) {
              final sync = SyncEngine.instance;
              return IconButton(
                tooltip: sync.error ?? tr('Sync now'),
                visualDensity: VisualDensity.compact,
                onPressed: sync.running
                    ? null
                    : () => _syncPressed(context, sync.error, onSync),
                icon: sync.running
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: _mutedColor,
                        ),
                      )
                    : Icon(
                        sync.error != null ? Icons.sync_problem : Icons.sync,
                        color: sync.error != null
                            ? Theme.of(context).colorScheme.error
                            : _mutedColor,
                      ),
              );
            },
          ),
        ],
        if (monthGrid != null)
          IconButton(
            // Named as in settings.
            tooltip: monthGrid! ? tr('List') : tr('Calendar grid'),
            onPressed: onToggleGrid,
            icon: Icon(
              monthGrid! ? Icons.view_agenda_outlined : Icons.grid_view,
              color: _mutedColor,
            ),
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
          tooltip: tr('Previous'),
          onPressed: onPrev,
          icon: Icon(Icons.chevron_left, color: _inkColor),
        ),
        IconButton(
          tooltip: tr('Next'),
          onPressed: onNext,
          icon: Icon(Icons.chevron_right, color: _inkColor),
        ),
      ],
    );
  }
}

/// Top-bar menu that switches individual calendars on and off.
class _CalendarFilter extends StatelessWidget {
  const _CalendarFilter({required this.onChanged});
  final VoidCallback onChanged;

  /// The checkbox list, shared by the header menu and the phone dialog.
  static Widget _list(
    List<CalendarInfo> calendars,
    Map<String, bool> visible,
    VoidCallback onChanged,
  ) => StatefulBuilder(
    builder: (context, setState) {
      void setAll(bool on) {
        setState(() {
          for (final c in calendars) {
            visible[c.id] = on;
            CalendarService.instance.setCalendarVisible(c.id, on);
          }
        });
        onChanged();
      }

      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420, minWidth: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => setAll(true),
                  child: Text(tr('All')),
                ),
                TextButton(
                  onPressed: () => setAll(false),
                  child: Text(tr('None')),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final c in calendars)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
                        value: visible[c.id],
                        title: Row(
                          children: [
                            _CalendarChip(c.color),
                            Flexible(
                              child: Text(
                                c.accountName == null || c.accountName!.isEmpty
                                    ? c.name
                                    : '${c.name} · ${c.accountName}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        onChanged: (v) {
                          setState(() => visible[c.id] = v ?? true);
                          CalendarService.instance
                              .setCalendarVisible(c.id, v ?? true)
                              .then((_) => onChanged());
                        },
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  /// Dialog variant, used from the phone drawer.
  static Future<void> pick(BuildContext context, VoidCallback onChanged) async {
    final service = CalendarService.instance;
    final calendars = await service.listCalendars();
    if (!context.mounted || calendars.isEmpty) return;
    final visible = <String, bool>{
      for (final c in calendars) c.id: await service.isCalendarVisible(c.id),
    };
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: _paperColor,
        child: _list(calendars, visible, onChanged),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final service = CalendarService.instance;
    final calendars = await service.listCalendars();
    if (!context.mounted || calendars.isEmpty) return;
    final visible = <String, bool>{
      for (final c in calendars) c.id: await service.isCalendarVisible(c.id),
    };
    if (!context.mounted) return;
    final box = context.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final size = MediaQuery.of(context).size;
    await showMenu<void>(
      context: context,
      position: RelativeRect.fromLTRB(
        origin.dx,
        origin.dy + box.size.height,
        size.width - origin.dx,
        0,
      ),
      items: [
        PopupMenuItem<void>(
          enabled: false,
          padding: EdgeInsets.zero,
          child: _list(calendars, visible, onChanged),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tr('Calendars'),
    visualDensity: VisualDensity.compact,
    onPressed: () => _open(context),
    icon: Icon(Icons.filter_list, color: _mutedColor),
  );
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

/// The body with the corner garlands: the top one scrolls away with the
/// content and the bottom one only comes into view at the end of it.
class _ScrollingCorners extends StatefulWidget {
  const _ScrollingCorners({required this.look, required this.dark, required this.child});

  final ExportLook look;
  final bool dark;
  final Widget child;

  @override
  State<_ScrollingCorners> createState() => _ScrollingCornersState();
}

class _ScrollingCornersState extends State<_ScrollingCorners> {
  final _offset = ValueNotifier<(double, double)>((0, 0));

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  bool _onNotification(Notification n) {
    if (n is ScrollNotification || n is ScrollMetricsNotification) {
      final m = n is ScrollNotification
          ? n.metrics
          : (n as ScrollMetricsNotification).metrics;
      if (m.axis == Axis.vertical && (n as ViewportNotificationMixin).depth == 0) {
        final v = (m.pixels.clamp(0.0, double.infinity),
            m.maxScrollExtent.isFinite ? m.maxScrollExtent : 0.0);
        if (v != _offset.value) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _offset.value = v;
          });
        }
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      NotificationListener<Notification>(
        onNotification: _onNotification,
        child: widget.child,
      ),
      Positioned.fill(
        child: IgnorePointer(
          child: ClipRect(
            child: CustomPaint(
              painter: CornerArtPainter(widget.look, dark: widget.dark, scroll: _offset),
            ),
          ),
        ),
      ),
    ],
  );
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
      body = LayoutBuilder(
        builder: (context, box) {
          if (!box.hasBoundedHeight) return child;
          final h = themeStripHeight(box.maxHeight);
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  themeStripInset,
                  themeStripInset,
                  themeStripInset,
                  themeStripInset - 6,
                ),
                child: SizedBox(
                  height: h - themeStripInset - (themeStripInset - 6),
                  width: double.infinity,
                  child: _ThemeStrip(art: art),
                ),
              ),
              Expanded(child: child),
            ],
          );
        },
      );
    }
    // Grain and page edges, if switched on, lie over the pages (the pages
    // paint their own opaque paper, which would hide grain underneath).
    final textured = EffectsSettings.instance.paperTexture;
    final edges = EffectsSettings.instance.pageEdges;
    final watermark = art != null && art.style == ThemeStyle.watermark;
    final look = Palette.look;
    final corners = look != null && look.corners;
    final inner = !textured && !edges && !watermark && !corners
        ? body
        : Stack(
            fit: StackFit.passthrough,
            children: [
              if (watermark)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ThemePicture(
                      art: art,
                      opacity: Palette.dark ? 0.14 : 0.10,
                    ),
                  ),
                ),
              if (corners)
                _ScrollingCorners(look: look, dark: Palette.dark, child: body)
              else
                body,
              if (textured)
                Positioned.fill(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _GrainPainter(dark: Palette.dark),
                      ),
                    ),
                  ),
                ),
              if (edges)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _EdgesPainter(dark: Palette.dark),
                    ),
                  ),
                ),
            ],
          );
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
        child: Stack(
          fit: StackFit.expand,
          children: [
            ThemePicture(art: art),
            // A veil of paper colour so it sits on the page, not above it.
            ColoredBox(color: _paperColor.withValues(alpha: 0.14)),
          ],
        ),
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
      child: Center(child: Container(width: 1, color: _ruleColor)),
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
    this.onEventSave,
    this.onAddPhoto,
  });

  final String storageKey, title;

  /// Opens the picture chooser for this section; null hides the button.
  final VoidCallback? onAddPhoto;

  /// Saves an event changed on its line (tapping a line edits it there);
  /// null leaves the lines as they are.
  final Future<void> Function(CalendarEvent event, EventEdit edit)? onEventSave;
  final List<CalendarEvent> events;
  final String? dateLabel;
  final bool isToday, isWeekend;

  /// Optional ARGB day colour, and the callback that opens the colour picker.
  final int? color;
  final VoidCallback? onStyle;

  /// When [onCreateEvent] is set, the day shows an "add event" line.
  final DateTime? date;
  final CreateEvent? onCreateEvent;
}

class _Page extends StatefulWidget {
  const _Page({
    required this.sections,
    required this.notes,
    this.weighted = false,
  });

  final List<Section> sections;

  /// Phones: days share the height by how much is written in them, instead of
  /// equally, so a whole week fits on one page.
  final bool weighted;
  final Notes notes;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with SingleTickerProviderStateMixin {
  static const _pad = 9.0;
  static const _compact = 44.0; // a squeezed day: its header and a sliver

  int? _focused;

  /// Days whose "+n more" was tapped: they show every event.
  final _expanded = <String>{};

  /// The event being edited on its line ([_eventKey]), if any.
  String? _editing;

  static const _overhead = 44.0; // day header plus the section's padding

  final _lineCache = <String, int>{};

  /// How many lines [text] takes when wrapped to [width], as the field will.
  int _noteLines(String text, double width) {
    return _lineCache.putIfAbsent('${width.round()}|${MediaQuery.textScalerOf(context).scale(16)}|$text', () {
      if (_lineCache.length > 200) _lineCache.clear();
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 16, height: _lineFactor(context, _lineHeight, 16)),
        ),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        strutStyle: StrutStyle(
          fontSize: 16,
          height: _lineFactor(context, _lineHeight, 16),
          forceStrutHeight: true,
        ),
      )..layout(maxWidth: math.max(40, width));
      final n = tp.computeLineMetrics().length;
      tp.dispose();
      return n;
    });
  }

  /// Height a section needs to show everything in it, in pixels.
  double _needed(Section sec, {required bool freeLine, required double width}) {
    var lines = sec.events.length.toDouble();
    if (_expanded.contains(sec.storageKey)) lines += 1; // "Show less"
    if (sec.onCreateEvent != null && sec.date != null) lines += 1;
    final text = widget.notes[sec.storageKey] ?? '';
    if (text.trim().isNotEmpty) {
      lines += _noteLines(text, width);
    } else if (freeLine || sec.date != null) {
      // A day always keeps a line for notes (see _SectionView), so the
      // events must fit above it.
      lines += 1;
    }
    var px = _overhead + lines * _lineHeight;
    // The day must be tall enough to show all of its handwriting, at the
    // size [_SectionInk] shows it.
    final strokes = InkBook.instance.strokesOf(sec.storageKey);
    final zoom = inkZoom(strokes, Size(width + 28, double.infinity));
    for (final st in strokes) {
      px = math.max(px, st.bounds.bottom * zoom + 6);
    }
    // The day must be tall enough to hold its photos. Only their size
    // counts: the photos are kept inside the day (see SectionPhotos'
    // keepInside), so moving one never changes the day's height.
    for (final ph in PhotoBook.instance.on(sec.storageKey)) {
      final w = (ph.width * (width + 28)).clamp(28.0, 4000.0);
      final photoH = (w - 2 * photoBorder) / ph.aspect + 2 * photoBorder;
      px = math.max(px, photoH + 8);
    }
    if (sec.date == null) px = math.max(px, _overhead + 4 * _lineHeight);
    return px;
  }

  /// Gives every day what it needs, then shares out what is left equally.
  (List<double>, bool) _weightedHeights(double h, double width) {
    final secs = widget.sections;
    for (final free in [true, false]) {
      final need = [
        for (final s in secs) _needed(s, freeLine: free, width: width),
      ];
      final total = need.fold(0.0, (a, b) => a + b);
      if (total <= h || !free) {
        final extra = (h - total) / secs.length;
        // Too much to fit even bare: the page scrolls instead.
        return total <= h
            ? ([for (final n in need) n + extra], false)
            : (need, true);
      }
    }
    return (const [], false);
  }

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

  /// One scroll view whatever the layout, so switching layouts never
  /// rebuilds the note fields (that would drop the keyboard).
  final _scroll = ScrollController();

  /// Where the page was last sent, so it is moved only when that changes and
  /// otherwise stays where the user scrolled it.
  double? _sentTo;

  /// Whether the keyboard was up for a day last time, and where the page
  /// was scrolled before it came up: closing the keyboard returns there.
  bool _wasTyping = false;
  double _beforeTyping = 0;

  /// Glides the days between the normal page and the typing layout, instead
  /// of jumping: when the layout changes, the days start from the heights
  /// (and scroll) they had and ease to the new ones.
  late final _glide =
      AnimationController(
        vsync: this,
        value: 1,
        duration: const Duration(milliseconds: 280),
      )..addListener(() {
        if (mounted) setState(() {});
      });
  String? _layoutKey;
  List<double> _shown = const [], _from = const [];
  List<double> _shownLine = const [], _fromLine = const [];
  double _fromOffset = 0, _fromBelow = 0, _shownBelow = 0;
  bool _glidePending = false;

  @override
  void dispose() {
    _glide.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollTo(double? target) {
    if (target == _sentTo) return;
    _sentTo = target;
    if (target == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      _scroll.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: _pad),
      // Days grow to show their photos, but only once a photo is let go of.
      child: ValueListenableBuilder(
        valueListenable: PhotoBook.instance.laidOut,
        builder: (context, value, child) =>
            LayoutBuilder(builder: (context, box) => _layout(box, inset)),
      ),
    );
  }

  Widget _layout(BoxConstraints box, double inset) {
    final sections = widget.sections;
    final h = box.maxHeight;
    final n = sections.length;
    final width = box.maxWidth - 28;
    final f = _focused != null && _focused! < n ? _focused : null;
    final typing = inset > 0 && f != null;
    // What is left above the keyboard, which lies over the page.
    final overlap = math.max(0.0, inset - _gapBelow);
    final visible = h + _pad - overlap;

    var heights = List<double>.filled(n, h / n);
    var scrolls = false;
    if (widget.weighted) {
      final (hs, scroll) = _weightedHeights(h, width);
      heights = [...hs];
      scrolls = scroll;
    }
    final open = [
      for (var i = 0; i < n; i++)
        if (_expanded.contains(sections[i].storageKey)) i,
    ];
    if (open.isNotEmpty && !scrolls) {
      // Opened days take what they need; the others give way.
      var taken = 0.0, rest = 0.0;
      for (final i in open) {
        heights[i] = math.max(
          heights[i],
          _needed(sections[i], freeLine: true, width: width),
        );
        taken += heights[i];
      }
      for (var i = 0; i < n; i++) {
        if (!open.contains(i)) rest += heights[i];
      }
      final room = h - taken;
      if (rest > room) {
        for (var i = 0; i < n; i++) {
          if (!open.contains(i)) {
            heights[i] = math.max(_compact, heights[i] * room / rest);
          }
        }
      }
    }

    // The days as they are without the keyboard.
    final base = [...heights];

    // Where the page should be scrolled to; null leaves it to the user.
    double? target;
    // Room under the last day, so the day in use can be scrolled clear of
    // the keyboard.
    var below = 0.0;
    // Typing focuses on the day: either the others shrink to a header strip
    // (when that leaves the day enough room, on the big pages of a tablet),
    // or the day fills everything above the keyboard and the others are
    // reached by scrolling.
    if (typing && !_wasTyping) {
      _beforeTyping = _scroll.hasClients ? _scroll.offset : 0;
    }
    final stoppedTyping = _wasTyping && !typing;
    _wasTyping = typing;
    final strips = (n - 1) * _compact;
    final focusMode =
        typing &&
        (widget.weighted ||
            scrolls ||
            visible - strips < _overhead + 4 * _lineHeight);
    if (focusMode) {
      final day = f;
      heights[day] = visible;
      var before = 0.0;
      for (var i = 0; i < day; i++) {
        before += heights[i];
      }
      target = before;
      below = overlap;
      scrolls = true;
    } else if (typing) {
      final day = f;
      final normal = math.max(heights[day], h / n).toDouble();
      final other = ((visible - normal) / (n - 1))
          .clamp(_compact, math.max(_compact, h / n))
          .toDouble();
      for (var i = 0; i < n; i++) {
        if (i != day) heights[i] = other;
      }
      // Still not enough: the page slides up so the day stays in view.
      target = math.max(0.0, other * day + normal - visible);
      below = overlap;
    } else if (scrolls) {
      below = inset;
      if (stoppedTyping) target = _beforeTyping;
    } else {
      target = 0;
    }
    // Glide from what was on screen to the new layout when it changes.
    final key = '$n/$typing/$focusMode/$f';
    if (_layoutKey != null && key != _layoutKey && _shown.length == n) {
      _from = _shown;
      _fromLine = _shownLine;
      _fromOffset = _scroll.hasClients ? _scroll.offset : 0;
      _fromBelow = _shownBelow;
      _glidePending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _glidePending = false;
        _glide.forward(from: 0);
      });
    }
    _layoutKey = key;
    final gliding = _glidePending || _glide.isAnimating;
    final t = _glidePending ? 0.0 : Curves.easeOutCubic.transform(_glide.value);
    final shown = gliding && _from.length == n
        ? [for (var i = 0; i < n; i++) _from[i] + (heights[i] - _from[i]) * t]
        : heights;
    if (gliding) {
      // Room for both the old and the new scroll position on the way.
      below = math.max(below, _fromBelow);
      if (target != null) {
        final at = _fromOffset + (target - _fromOffset) * t;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          _scroll.jumpTo(at.clamp(0.0, _scroll.position.maxScrollExtent));
        });
      }
      // Not a real place: the first frame after the glide lands exactly.
      _sentTo = double.nan;
    } else {
      _scrollTo(target);
    }
    _shown = shown;
    _shownBelow = below;
    // Lines grow on the day being typed in, along the same glide.
    final lines = [
      for (var i = 0; i < n; i++)
        focusMode && i == f ? _focusLineHeight : _lineHeight,
    ];
    final shownLine = gliding && _fromLine.length == n
        ? [
            for (var i = 0; i < n; i++)
              _fromLine[i] + (lines[i] - _fromLine[i]) * t,
          ]
        : lines;
    _shownLine = shownLine;

    final selectedPhoto = PhotoBook.instance[PhotoBook.instance.selected ?? ''];
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < n; i++)
          SizedBox(
            key: ValueKey(sections[i].storageKey),
            height: shown[i],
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
                // A photo being moved or resized may reach past its day
                // until it is let go of and the day grows to hold it.
                clipBehavior: selectedPhoto?.section == sections[i].storageKey
                    ? Clip.none
                    : Clip.hardEdge,
                child: _LineScope(
                  line: shownLine[i],
                  child: _SectionView(
                  section: sections[i],
                  notes: widget.notes,
                  fullEvents: widget.weighted,
                  typing: typing && i == f,
                  // Photos keep their place on the day as it is normally
                  // laid out, however much it grows or shrinks for typing.
                  photoHeight: base[i],
                  inkHeight: widget.weighted
                      ? double.infinity
                      : math.max(h / n, base[i]),
                  // While typing, the notes come first; "Show all" waits.
                  expanded:
                      !(typing && i == f) &&
                      _expanded.contains(sections[i].storageKey),
                  onToggleExpand: () => setState(() {
                    final k = sections[i].storageKey;
                    if (!_expanded.remove(k)) _expanded.add(k);
                  }),
                  editing: _editing,
                  onEdit: (e) => setState(() => _editing = _eventKey(e)),
                  // Only if no other line has been opened since.
                  onEndEdit: (e) {
                    if (_editing == _eventKey(e)) {
                      setState(() => _editing = null);
                    }
                  },
                ),
                ),
              ),
            ),
          ),
      ],
    );
    return ClipRect(
      child: SingleChildScrollView(
        controller: _scroll,
        physics: scrolls ? null : const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(bottom: below),
        child: column,
      ),
    );
  }
}

/// A day's free-text lines. Owns its controller, so the cursor and focus
/// survive the day being resized or its events changing.
class _NoteField extends StatefulWidget {
  const _NoteField({super.key, required this.notes, required this.storageKey});

  final Notes notes;
  final String storageKey;

  @override
  State<_NoteField> createState() => _NoteFieldState();
}

class _NoteFieldState extends State<_NoteField> {
  late final _controller = TextEditingController(
    text: widget.notes[widget.storageKey],
  );
  final _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A note that arrived from sync replaces the text, but never under the
    // cursor of someone typing.
    final line = _LineScope.of(context);
    final stored = widget.notes[widget.storageKey] ?? '';
    if (!_focus.hasFocus && _controller.text != stored) {
      _controller.text = stored;
    }
    return ListenableBuilder(
      listenable: InkSettings.instance,
      builder: (context, _) => TextField(
        controller: _controller,
        focusNode: _focus,
        onChanged: (v) => widget.notes[widget.storageKey] = v,
        maxLines: null,
        expands: true,
        // The system's own handwriting-to-text would compete with the ink layer.
        stylusHandwritingEnabled: !InkSettings.instance.penOn,
        cursorColor: _accentColor,
        // As tall as the letters, not the whole ruled line: a full-height
        // caret runs through the rule under the text.
        cursorHeight: _caretHeight(context, 16, line),
        style: TextStyle(
          fontSize: 16,
          color: _inkColor,
          height: _lineFactor(context, line, 16),
        ),
        strutStyle: StrutStyle(
          fontSize: 16,
          height: _lineFactor(context, line, 16),
          forceStrutHeight: true,
        ),
        decoration: const InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

class _SectionView extends StatelessWidget {
  const _SectionView({
    required this.section,
    required this.notes,
    this.fullEvents = false,
    this.typing = false,
    this.photoHeight,
    this.inkHeight,
    this.expanded = false,
    this.onToggleExpand,
    this.editing,
    this.onEdit,
    this.onEndEdit,
  });

  /// The day shows all its events (tapped "+n more"); [onToggleExpand]
  /// switches that on and off.
  final bool expanded;

  /// The event being edited on its line ([_eventKey]), and how to start
  /// and end editing one.
  final String? editing;
  final ValueChanged<CalendarEvent>? onEdit, onEndEdit;
  final VoidCallback? onToggleExpand;

  /// Events may use the whole section, not just 60% of it (phones).
  final bool fullEvents;

  /// The keyboard is up for this day: its notes get room first.
  final bool typing;

  /// The height photos are laid out on (they are placed by fractions of
  /// it); null for the day's actual height.
  final double? photoHeight;

  /// See [_SectionInk.height].
  final double? inkHeight;

  final Section section;
  final Notes notes;

  @override
  Widget build(BuildContext context) {
    final line = _LineScope.of(context);
    final color = section.isWeekend ? _mutedColor : _inkColor;
    final tint = section.color == null
        ? null
        : Palette.day(Color(section.color!));
    final outline = section.isToday && EffectsSettings.instance.todayOutline;
    final look = Palette.look;
    final rawWash = section.date == null ? null : look?.weekdayWash?[section.date!.weekday - 1];
    final wash = rawWash == null ? null : Palette.day(rawWash);
    final headTint = tint ?? wash;
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
          child: Container(
            padding: outline
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
                : null,
            decoration: BoxDecoration(
              color: tint?.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(4),
              border: outline
                  ? Border.all(
                      color: _mutedColor.withValues(alpha: 0.55),
                      width: 1,
                    )
                  : null,
            ),
            child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _HeaderDeco(
                      look: look,
                      weekday: section.date?.weekday ?? 1,
                      child: InkWell(
                      onTap: section.onStyle,
                      child: Container(
                        decoration: BoxDecoration(
                          color: headTint,
                          borderRadius: headTint == null
                              ? null
                              : const BorderRadius.vertical(
                                  top: Radius.circular(4),
                                ),
                          border: Border(
                              bottom: BorderSide(
                                  color: look?.accent ?? _ruleColor,
                                  width: look?.accent == null ? 1 : 1.6)),
                        ),
                        padding: EdgeInsets.only(
                          bottom: 2,
                          left: headTint == null ? 0 : 6,
                          right: headTint == null ? 0 : 6,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            if (section.dateLabel != null) ...[
                              Text.rich(
                                TextSpan(
                                  children: [
                                    if (section.isToday)
                                      // Marks today: sits on the text baseline
                                      // so it is centred on the digits' height.
                                      WidgetSpan(
                                        alignment:
                                            PlaceholderAlignment.baseline,
                                        baseline: TextBaseline.alphabetic,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            right: 5,
                                            bottom: 6.3,
                                          ),
                                          child: Container(
                                            width: 3,
                                            height: 3,
                                            decoration: BoxDecoration(
                                              color: _accentColor,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                        ),
                                      ),
                                    TextSpan(text: section.dateLabel!),
                                  ],
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w300,
                                    color: color,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Text(
                              section.title,
                              style: TextStyle(
                                fontSize: 12,
                                letterSpacing: 1.2,
                                color: color,
                              ),
                            ),
                            const Spacer(),
                            if (section.onAddPhoto != null)
                              Tooltip(
                                message: tr('Add a photo'),
                                child: InkWell(
                                  onTap: section.onAddPhoto,
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal:
                                          MediaQuery.sizeOf(context).width < 600
                                          ? 14
                                          : 4,
                                    ),
                                    child: Icon(
                                      Icons.add_photo_alternate_outlined,
                                      size: 17,
                                      color: _mutedColor.withValues(
                                        alpha: 0.75,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) {
                          // Events take whole ruled lines, at most 60% of the
                          // section (all of it on phones, or once "+n more"
                          // was tapped). The notes always keep a line to tap
                          // into, and while being typed in, most of the day.
                          final composer =
                              section.onCreateEvent != null &&
                              section.date != null;
                          final share = typing
                              ? 0.4
                              : fullEvents || expanded
                              ? 1.0
                              : 0.6;
                          final noteLine = fullEvents && !expanded && !typing
                              ? 1
                              : 0;
                          final reserved = (composer ? 1 : 0) + noteLine;
                          // A short day (a tablet held sideways) would get a
                          // single line, which "+n more" takes alone: no
                          // event at all shows. Give it two (one event and
                          // "+n more") while the notes still keep a line.
                          final total = (box.maxHeight / line + 1e-6).floor();
                          final atLeast = typing
                              ? 0
                              : math.min(2, total - reserved - 1);
                          var maxLines = math
                              .max(
                                (box.maxHeight * share / line + 1e-6).floor() -
                                    reserved,
                                atLeast,
                              )
                              .clamp(0, 1000);
                          final events = section.events;
                          // Even shorter (a small window): the events still
                          // get a line, so they never vanish without a
                          // trace; the line to add one waits until the day
                          // is opened with "+n more" if there's no room.
                          var showComposer = composer;
                          // No room for an event and the add line: "+n
                          // more" alone, which opens the day with both.
                          var onlyMore = false;
                          if (!typing &&
                              maxLines == 0 &&
                              events.isNotEmpty &&
                              total >= 1) {
                            if (total - reserved >= 1) {
                              maxLines = 1;
                            } else if (!expanded) {
                              maxLines = 1;
                              showComposer = false;
                              onlyMore = true;
                            }
                          }
                          final overflow =
                              onlyMore ||
                              !expanded && events.length > maxLines;
                          // One line only: the first event, with "+n" at
                          // its end, rather than "+n more" alone and a day
                          // that looks empty.
                          final inlineMore = overflow && maxLines == 1;
                          var shown = overflow
                              ? events
                                    .take(
                                      inlineMore
                                          ? 1
                                          : (maxLines - 1).clamp(0, maxLines),
                                    )
                                    .toList()
                              : events;
                          // The event being edited stays on the page, in
                          // the last place shown if it was further down.
                          final edited = events.indexWhere(
                            (e) => _eventKey(e) == editing,
                          );
                          if (edited >= shown.length) {
                            shown = [
                              ...shown.take(math.max(0, shown.length - 1)),
                              events[edited],
                            ];
                          }
                          final more = events.length - shown.length;
                          return CustomPaint(
                            painter: _RulesPainter(line),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final e in shown)
                                        if (_eventKey(e) == editing &&
                                            section.date != null &&
                                            section.onCreateEvent != null)
                                          _EventComposer(
                                            key: ValueKey('edit/$editing'),
                                            date: section.date!,
                                            onCreate: section.onCreateEvent!,
                                            editing: e,
                                            onSave: (x) =>
                                                section.onEventSave!(e, x),
                                            onClose: () => onEndEdit?.call(e),
                                          )
                                        else
                                          _EventLine(
                                            event: e,
                                            moreAfter:
                                                inlineMore &&
                                                    identical(e, shown.last)
                                                ? more
                                                : null,
                                            onMoreTap: onToggleExpand,
                                            onTap:
                                                section.onEventSave == null ||
                                                    onEdit == null
                                                ? null
                                                : () => onEdit!(e),
                                            onPeopleTap:
                                                section.onEventSave == null
                                                ? null
                                                : () => _editPeopleOf(
                                                    context,
                                                    e,
                                                    (x) => _saveShowingErrors(
                                                      context,
                                                      () => section.onEventSave!(e, x),
                                                    ),
                                                  ),
                                          ),
                                      if (more > 0 &&
                                          maxLines > 0 &&
                                          !inlineMore)
                                        _EventLine.more(
                                          count: more,
                                          onTap: onToggleExpand,
                                        ),
                                      if (expanded)
                                        _EventLine.more(
                                          count: -1,
                                          onTap: onToggleExpand,
                                        ),
                                      if (showComposer)
                                        _EventComposer(
                                          key: ValueKey(
                                            'compose/${section.storageKey}',
                                          ),
                                          date: section.date!,
                                          onCreate: section.onCreateEvent!,
                                        ),
                                      Expanded(
                                        child: _NoteField(
                                          // New key per section so text doesn't leak across weeks.
                                          key: ValueKey(section.storageKey),
                                          notes: notes,
                                          storageKey: section.storageKey,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (photoHeight == null)
          Positioned.fill(
            child: SectionPhotos(
              section: section.storageKey,
              keepInside: fullEvents,
            ),
          )
        else
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: photoHeight,
            child: SectionPhotos(
              section: section.storageKey,
              keepInside: fullEvents,
            ),
          ),
        // Handwriting covers the section and a margin around it, so a stroke
        // starting just beside the date still lands on the page.
        Positioned.fill(
          child: _SectionInk(storageKey: section.storageKey, height: inkHeight),
        ),
      ],
    );
  }
}

/// Small coloured chip shown before an event's title: which calendar it is in.
class _CalendarChip extends StatelessWidget {
  const _CalendarChip(this.color);
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (color == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: Container(
        width: 6,
        height: 11,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

/// The calendar chip's place at the start of an event line, the same width
/// whether or not there is a colour to show, so the times line up. On a phone
/// the slot reaches a little left of the chip so a thumb can land on it when
/// it is the calendar picker. [outline]: no colour yet, but still tappable.
class _ChipSlot extends StatelessWidget {
  const _ChipSlot(this.color, {this.outline = false});
  final Color? color;
  final bool outline;

  static double width(BuildContext context) =>
      11.0 + (MediaQuery.sizeOf(context).width < 600 ? 9 : 0);

  @override
  Widget build(BuildContext context) {
    final extra = width(context) - 11;
    return SizedBox(
      width: width(context),
      height: _LineScope.of(context),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.only(left: extra),
          child: color == null && outline
              ? Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: Container(
                    width: 6,
                    height: 11,
                    decoration: BoxDecoration(
                      border: Border.all(color: _mutedColor, width: 1),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                )
              : _CalendarChip(color),
        ),
      ),
    );
  }
}

/// One read-only calendar event, occupying exactly one ruled line.
class _EventLine extends StatefulWidget {
  const _EventLine({
    required CalendarEvent this.event,
    this.onTap,
    this.onPeopleTap,
    this.moreAfter,
    this.onMoreTap,
  }) : moreCount = 0;

  /// "+n more" (or, with a negative [count], "Show less").
  const _EventLine.more({required int count, this.onTap})
    : event = null,
      onPeopleTap = null,
      moreAfter = null,
      onMoreTap = null,
      moreCount = count;

  /// A day with room for one line only: how many more events it has, said
  /// at the end of this one ("+2"), so the day never looks empty. Zero
  /// still offers to open the day ("+").
  final int? moreAfter;
  final VoidCallback? onMoreTap;

  final VoidCallback? onTap;

  /// Tapping the names after the title: change who's coming straight away.
  final VoidCallback? onPeopleTap;
  final CalendarEvent? event;
  final int moreCount;

  @override
  State<_EventLine> createState() => _EventLineState();
}

class _EventLineState extends State<_EventLine> {
  final _peopleTap = TapGestureRecognizer();


  @override
  void dispose() {
    _peopleTap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final onTap = widget.onTap;
    final line = _LineScope.of(context);
    final moreCount = widget.moreCount;
    _peopleTap.onTap = widget.onPeopleTap;
    final time = e == null
        ? ''
        : e.isAllDay
        ? tr('All day')
        : timeOf(e.start);
    final people = e == null ? const <Attendee>[] : eventPeople(e);
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: line,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (e != null) ...[
              // The calendar's colour leads the line; its slot is the same
              // width (chip plus gap) with or without a colour, so the times
              // stay in one column.
              _ChipSlot(CalendarService.instance.calendarColor(e.calendarId)),
              SizedBox(
                width: 52,
                // Shrinks rather than wraps: "All day" is wide in some fonts.
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    time,
                    maxLines: 1,
                    softWrap: false,
                    strutStyle: _lineStrut(context, line),
                    style: TextStyle(fontSize: 12, color: _mutedColor),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: e.title.trim().isEmpty ? tr('(No title)') : e.title,
                      ),
                      if (people.isNotEmpty)
                        TextSpan(
                          text:
                              '  ${people.map((p) => p.name ?? p.email).join(', ')}',
                          style: TextStyle(fontSize: 12, color: _mutedColor),
                          recognizer: widget.onPeopleTap == null
                              ? null
                              : _peopleTap,
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: _lineStrut(context, line),
                  style: TextStyle(fontSize: 14, color: _inkColor),
                ),
              ),
              if (widget.moreAfter case final n?)
                InkWell(
                  onTap: widget.onMoreTap,
                  // At least 44 wide to hit with a finger; as tall as the line
                  // (a taller one would push the ruled lines apart).
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 44),
                    child: Text(
                      n > 0 ? '+$n' : '+',
                      textAlign: TextAlign.center,
                      strutStyle: _lineStrut(context, line),
                      style: TextStyle(fontSize: 12, color: _mutedColor),
                    ),
                  ),
                ),
            ] else
              Text(
                moreCount < 0
                    ? tr('Show less')
                    : tr('+{n} more', {'n': moreCount}),
                strutStyle: _lineStrut(context, line),
                style: TextStyle(fontSize: 12, color: _mutedColor),
              ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal ruled lines, aligned to the text line height.
class _RulesPainter extends CustomPainter {
  _RulesPainter(this.line)
      : color = _ruleColor,
        dots = Palette.look?.rules == RuleKind.dots;

  final double line;

  /// Taken when built, so the rules are drawn again only when they change
  /// (not on every rebuild of the page).
  final Color color;
  final bool dots;

  @override
  void paint(Canvas canvas, Size size) {
    if (dots) {
      // One call for all the dots of a line: drawing thousands of circles
      // one by one is slow, the more so in a browser.
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round;
      for (var y = line - 3; y < size.height; y += line) {
        canvas.drawPoints(ui.PointMode.points, [
          for (var x = 0.0; x < size.width; x += 7) Offset(x + 1, y),
        ], paint);
      }
      return;
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var y = line - 3; y < size.height; y += line) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_RulesPainter old) =>
      old.line != line || old.color != color || old.dots != dots;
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
    this.grid = false,
  });

  /// A calendar grid instead of a list of days.
  final bool grid;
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
    if (grid) {
      return (
        Padding(padding: const EdgeInsets.all(12), child: _grid()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: _MonthNotes(
            storageKey: 'month-${_key(month)}',
            notes: notes,
          ),
        ),
      );
    }
    final days = _days;
    final leftCount = days < _perPage ? days : _perPage;
    final rightDays = days - leftCount;
    // Rows left over on the right page become the month's notes area.
    final noteRows = _perPage - rightDays;
    Widget row(int d) => _row(d, phone: false);
    return (
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          children: [
            for (var d = 1; d <= leftCount; d++) row(d),
            // Keep row heights identical to the right page on short months.
            for (var i = leftCount; i < _perPage; i++) const Spacer(),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          children: [
            for (var d = _perPage + 1; d <= days; d++) row(d),
            Expanded(
              flex: noteRows,
              child: _MonthNotes(
                storageKey: 'month-${_key(month)}',
                notes: notes,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _grid() => _MonthGrid(
    month: month,
    events: events,
    dayColors: dayColors,
    onDayTap: onDayTap,
    onDayStyle: onDayStyle,
  );

  @override
  Widget build(BuildContext context) {
    // Phone: one page, scrolling, instead of a cramped two-page spread.
    if (MediaQuery.sizeOf(context).width < 600) {
      if (grid) {
        return _BookFrame(
          child: Padding(padding: const EdgeInsets.all(8), child: _grid()),
        );
      }
      return _BookFrame(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          children: [
            for (var d = 1; d <= _days; d++) _row(d, phone: true),
            SizedBox(
              height: 220,
              child: _MonthNotes(
                storageKey: 'month-${_key(month)}',
                notes: notes,
              ),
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


  @override
  Widget build(BuildContext context) {
    final isToday = _key(date) == _key(AppClock.now());
    final isWeekend = date.weekday >= DateTime.saturday;
    final textColor = isWeekend ? _mutedColor : _inkColor;
    final startsWeek = date.weekday == DateTime.monday && date.day != 1;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        decoration: BoxDecoration(
          color: color == null
              ? null
              : Palette.day(Color(color!)).withValues(alpha: 0.6),
          border: Border(
            top: startsWeek ? BorderSide(color: _mutedColor) : BorderSide.none,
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
                      borderRadius: BorderRadius.circular(10),
                    )
                  : null,
              child: Text(
                '${date.day}',
                style: TextStyle(
                  fontSize: dense ? 11 : 12,
                  fontWeight: FontWeight.w300,
                  color: isToday ? _paperColor : textColor,
                ),
              ),
            ),
            SizedBox(
              width: dense ? 16 : 20,
              child: Text(
                dayNames[date.weekday - 1][0],
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: dense ? 9 : 10, color: _mutedColor),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(
                children: [
                  for (var i = 0; i < events.length; i++) ...[
                    Flexible(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onEventTap(events[i]),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              // The dot before it shrinks with it, so a
                              // day with many events never runs off the
                              // page.
                              if (i > 0)
                                TextSpan(
                                  text: '  ·  ',
                                  style: TextStyle(color: _mutedColor),
                                ),
                              if (!events[i].isAllDay)
                                TextSpan(
                                  text:
                                      '${timeOf(events[i].start)} ',
                                  style: TextStyle(color: _mutedColor),
                                ),
                              WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: _CalendarChip(
                                  CalendarService.instance.calendarColor(
                                    events[i].calendarId,
                                  ),
                                ),
                              ),
                              TextSpan(
                                text: events[i].title.trim().isEmpty
                                    ? tr('(No title)')
                                    : events[i].title,
                              ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: dense ? 10 : 11,
                            color: _inkColor,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthNotes extends StatefulWidget {
  const _MonthNotes({required this.storageKey, required this.notes});

  final String storageKey;
  final Notes notes;

  @override
  State<_MonthNotes> createState() => _MonthNotesState();
}

/// Owns the controller, so the cursor survives rebuilds (the keyboard
/// coming up on a tablet rebuilds the page).
class _MonthNotesState extends State<_MonthNotes> {
  late final _controller =
      TextEditingController(text: widget.notes[widget.storageKey]);
  final _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A note that arrived from sync, but never under the cursor.
    final stored = widget.notes[widget.storageKey] ?? '';
    if (!_focus.hasFocus && _controller.text != stored) {
      _controller.text = stored;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 2),
          child: Text(
            tr('NOTES'),
            style: TextStyle(
              fontSize: 12,
              letterSpacing: 1.2,
              color: _mutedColor,
            ),
          ),
        ),
        Expanded(
          child: CustomPaint(
            painter: _RulesPainter(_lineHeight),
            child: TextField(
              key: ValueKey(widget.storageKey),
              controller: _controller,
              focusNode: _focus,
              onChanged: (v) => widget.notes[widget.storageKey] = v,
              maxLines: null,
              expands: true,
              cursorColor: _accentColor,
              cursorHeight: _caretHeight(context, 16, _lineHeight),
              style: TextStyle(
                fontSize: 16,
                color: _inkColor,
                height: _lineFactor(context, _lineHeight, 16),
              ),
              strutStyle: StrutStyle(
                fontSize: 16,
                height: _lineFactor(context, _lineHeight, 16),
                forceStrutHeight: true,
              ),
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
              icon: Icon(icon, size: 20, color: on ? _inkColor : _mutedColor),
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
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ),
              Builder(
                builder: (context) {
                  final custom = InkPalette.isCustom(ink.color);
                  final selected = custom && !ink.erasing;
                  return InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () async {
                      final c = await pickColorOnWheel(
                        context,
                        InkPalette.resolve(ink.color),
                      );
                      if (c != null) ink.setColor(InkPalette.fromColor(c));
                    },
                    child: Tooltip(
                      message: tr('Colour wheel'),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: custom
                                ? InkPalette.resolve(ink.color)
                                : null,
                            gradient: custom
                                ? null
                                : const SweepGradient(
                                    colors: [
                                      Color(0xFFFF0000),
                                      Color(0xFFFFFF00),
                                      Color(0xFF00FF00),
                                      Color(0xFF00FFFF),
                                      Color(0xFF0000FF),
                                      Color(0xFFFF00FF),
                                      Color(0xFFFF0000),
                                    ],
                                  ),
                            border: Border.all(
                              color: selected
                                  ? _mutedColor
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              PopupMenuButton<InkTool>(
                tooltip: tr('Pen type'),
                initialValue: ink.tool,
                onSelected: ink.setTool,
                itemBuilder: (context) => [
                  for (final t in InkTool.values)
                    PopupMenuItem(
                      value: t,
                      child: Row(
                        children: [
                          Icon(_toolIcon(t), size: 20, color: _inkColor),
                          const SizedBox(width: 12),
                          Text(tr(InkSettings.nameOf(t))),
                        ],
                      ),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: !ink.erasing && !ink.lassoing
                        ? Palette.selected
                        : null,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_toolIcon(ink.tool), size: 20, color: _inkColor),
                      Icon(Icons.arrow_drop_down, size: 18, color: _mutedColor),
                    ],
                  ),
                ),
              ),
              tool(
                Icons.highlight_alt,
                tr('Select and move'),
                ink.lassoing,
                () => ink.setLassoing(!ink.lassoing),
              ),
              tool(
                Icons.auto_fix_normal_outlined,
                tr('Eraser'),
                ink.erasing,
                () => ink.setErasing(!ink.erasing),
              ),
              ValueListenableBuilder<int>(
                valueListenable: InkBook.instance.undoDepth,
                builder: (context, n, _) => tool(
                  Icons.undo,
                  tr('Undo'),
                  false,
                  n > 0 ? InkBook.instance.undo : null,
                ),
              ),
              tool(
                Icons.visibility_off_outlined,
                tr('Hide handwriting'),
                false,
                () => ink.setVisible(false),
              ),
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

/// The handwriting layer of one section, above its text. Ink from a larger
/// screen is shown smaller, so that all of it is on the page.
class _SectionInk extends StatefulWidget {
  const _SectionInk({required this.storageKey, this.height});

  final String storageKey;

  /// How high the section is as it is normally laid out: squeezed (another
  /// day is being typed in), its ink is covered, not shrunk. Infinite if it
  /// grows with its ink. Null: as high as it is, and what the keyboard takes.
  final double? height;

  @override
  State<_SectionInk> createState() => _SectionInkState();
}

class _SectionInkState extends State<_SectionInk> {
  double _zoom = 1;
  (String, Size)? _zoomOf;

  /// While the page stays open the ink only ever gets smaller: rubbing out
  /// the outermost stroke must not make the others jump.
  double _zoomFor(List<InkStroke> strokes, Size size) {
    final now = inkZoom(strokes, size);
    final of = (widget.storageKey, size);
    _zoom = of == _zoomOf && strokes.isNotEmpty ? math.min(_zoom, now) : now;
    _zoomOf = of;
    return _zoom;
  }

  @override
  Widget build(BuildContext context) {
    final storageKey = widget.storageKey;
    final book = InkBook.instance, ink = InkSettings.instance;
    return LayoutBuilder(
      builder: (context, box) => ListenableBuilder(
      listenable: Listenable.merge([ink, book.revisionOf(storageKey)]),
      builder: (context, _) {
        if (!ink.visible) return const SizedBox.shrink();
        final strokes = book.strokesOf(storageKey);
        final view = View.of(context);
        final height = widget.height ??
            box.maxHeight + view.viewInsets.bottom / view.devicePixelRatio;
        final area = Size(box.maxWidth, math.max(box.maxHeight, height));
        final zoom = _zoomFor(strokes, area);
        return FittedBox(
          fit: BoxFit.fill,
          child: SizedBox.fromSize(
            size: box.biggest / zoom,
            child: InkCanvas(
              strokes: strokes,
              resolveColor: InkPalette.resolve,
              enabled: ink.penOn,
              erasing: ink.erasing,
              lassoing: ink.lassoing,
              tool: ink.tool,
              color: ink.color,
              width: ink.width / zoom,
              zoom: zoom,
              edge: area / zoom,
              fingerDraws: ink.fingerDraws,
              onStroke: (s) => book.add(storageKey, s),
              onErase: (hit) => book.erase(storageKey, hit),
              onReplace: (old, moved) => book.replace(storageKey, old, moved),
              onDrawStart: PaperSounds.instance.penDown,
              onDrawSpeed: PaperSounds.instance.penSpeed,
              onDrawEnd: PaperSounds.instance.penUp,
            ),
          ),
        );
      },
      ),
    );
  }
}

/// Phone: the week, month or year follows a finger sideways, as far as it
/// goes, with the pages before and after sliding in beside it. Let go and it
/// settles on the nearest page (or the next one along, after a flick); the
/// page it lands on becomes the open one. A moving page can be caught again.
class _PageSwiper extends StatefulWidget {
  const _PageSwiper({
    super.key,
    required this.idAt,
    required this.page,
    required this.onTurn,
    this.onProgress,
    this.lowest,
    this.highest,
    this.revision,
  });

  /// Changes whenever the pages may look different: the pages built so far
  /// are dropped and built anew. The same after a turn, so the pages built
  /// stay, the next one along already as it was drawn. Null: built anew on
  /// every change.
  final int? revision;

  /// The furthest the pages may go either way, in steps from the open page
  /// (null: no end).
  final int? lowest, highest;

  /// Told where the pages are: [t] (0..1) of the way from the page [at] steps
  /// from the open one to the page after it.
  final void Function(int at, double t)? onProgress;

  /// What names the page [n] steps from the open one (a Monday, a month...),
  /// so the page slid in carries on as the open one.
  final Object Function(int n) idAt;

  /// Builds the page [n] steps from the open one.
  final Widget Function(int n) page;

  /// The page [steps] away (1 = next, -1 = previous) has slid fully in.
  final void Function(int steps) onTurn;

  @override
  State<_PageSwiper> createState() => _PageSwiperState();
}

class _PageSwiperState extends State<_PageSwiper>
    with SingleTickerProviderStateMixin {
  /// How far the open page has moved, in pixels (negative = to the left).
  late final _shift = AnimationController.unbounded(vsync: this);

  /// The page's width plus the desk showing between two pages.
  double _span = 1;
  static const _gap = 16.0;

  /// The page being slid to, in steps from the open one; null at rest or
  /// while a finger holds the pages.
  int? _target;

  /// Where the pages were when the finger came down, in pages.
  double _from = 0;

  /// The pages built since [_PageSwiper.revision] last changed, by id.
  final _pages = <Object, Widget>{};

  /// How many pages the open one has slid along (fractional mid-slide).
  double get _pos => -_shift.value / _span;

  @override
  void didUpdateWidget(_PageSwiper old) {
    super.didUpdateWidget(old);
    if (widget.revision == null || widget.revision != old.revision) {
      _pages.clear();
    }
  }

  @override
  void dispose() {
    InkSettings.instance.removeListener(_inkChanged);
    _shift.dispose();
    super.dispose();
  }

  Widget _page(int n) => _pages[widget.idAt(n)] ??= widget.page(n);

  /// The ids of the pages laid out in the last build.
  var _built = <Object>{};

  /// Pages out of view not laid out yet, waiting for the next frame.
  final _waiting = <Object>{};

  /// A page out of view that isn't there yet is first built in the frame
  /// after: a new view, or the open page after a swipe, shows that much
  /// sooner. It is hidden, so nothing looks different. And only once the
  /// pages are still: building one takes several frames' time on a phone,
  /// which mid-slide is a visible stutter.
  void _buildLater(Object id) {
    if (_waiting.isEmpty) _whenStill();
    _waiting.add(id);
  }

  void _whenStill() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _waiting.isEmpty) return;
      // Moving frames keep coming, so this is asked again on the next.
      if (_holding || _shift.isAnimating) return _whenStill();
      setState(() {
        _built.addAll(_waiting);
        _waiting.clear();
      });
    });
  }

  /// Whether a finger is on the pages.
  bool _holding = false;

  void _start(DragStartDetails d) {
    // Catch the pages where they are, even mid-slide.
    _shift.stop();
    _holding = true;
    _caught = _target;
    _target = null;
    _from = _pos;
  }

  /// Where the pages were sliding to when the finger caught them.
  int? _caught;

  void _drag(DragUpdateDetails d) {
    final lo = widget.lowest, hi = widget.highest;
    _shift.value = (_shift.value + (d.primaryDelta ?? 0)).clamp(
      hi == null ? double.negativeInfinity : -hi * _span,
      lo == null ? double.infinity : -lo * _span,
    );
  }

  void _end(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final p = _pos;
    final lo = p.floor();
    final frac = p - lo;
    final int n;
    // A flick goes on from where the pages were already headed: flicked
    // twice, two pages on, however short the second one.
    final caught = _caught;
    if (v < -300) {
      n = caught == null ? lo + 1 : math.max(lo + 1, caught + 1);
    } else if (v > 300) {
      final back = frac > 0 ? lo : lo - 1;
      n = caught == null ? back : math.min(back, caught - 1);
    } else if (p >= _from) {
      // Going forwards: a third of the way onto the next page is enough.
      n = frac > 1 / 3 ? lo + 1 : lo;
    } else {
      n = frac < 2 / 3 ? lo : lo + 1;
    }
    _go(n, v.abs());
  }

  /// Slides [dir] pages on (the header's arrows), as a swipe would. Taps
  /// while it slides add up.
  void turn(int dir) => _go((_target ?? _pos.round()) + dir, 0);

  void _go(int n, double speed) {
    _holding = false; // every drag ends here (let go or cancelled)
    // No bit shifts for "no end": on the web `-1 << 30` comes out positive,
    // the bounds cross and clamp throws, so no page would ever settle.
    final lo = widget.lowest, hi = widget.highest;
    if (lo != null && n < lo) n = lo;
    if (hi != null && n > hi) n = hi;
    _target = n;
    final target = -n * _span;
    final distance = (target - _shift.value).abs();
    // As fast as the flick, but never a jump nor a crawl.
    final ms = speed > 0
        ? (distance / speed * 1000).clamp(120, 320)
        : (distance / _span * 320).clamp(120, 320);
    // Completes only if it gets there: a finger catching it cancels it.
    _shift
        .animateTo(
          target,
          duration: Duration(milliseconds: ms.round()),
          curve: Curves.easeOutCubic,
        )
        .then((_) {
          if (!mounted || _target != n) return;
          _target = null;
          if (n == 0) return;
          widget.onTurn(n);
          _shift.value = 0;
        });
  }

  @override
  void initState() {
    super.initState();
    _shift.addListener(_report);
    InkSettings.instance.addListener(_inkChanged);
  }

  void _inkChanged() => setState(() {});

  void _report() {
    final p = _pos;
    final lo = p.floor();
    widget.onProgress?.call(lo, p - lo);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _span = box.maxWidth + _gap;
        final ink = InkSettings.instance;
        return _SwipeLayer(
          // With the pen on, a stroke across the page is writing: only
          // fingers that don't draw turn the week.
          devices: !ink.penOn
              ? null
              : ink.fingerDraws
              ? const {PointerDeviceKind.mouse, PointerDeviceKind.trackpad}
              : const {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                },
          onStart: _start,
          onUpdate: _drag,
          onEnd: _end,
          onCancel: () => _go(_pos.round(), 0),
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _shift,
              builder: (context, _) {
                final x = _shift.value;
                final p = _pos;
                // The one or two pages in view, wherever the finger took them,
                // and one more either side, built and laid out but not shown,
                // so no page is first built in the middle of a swipe.
                final lo = p.floor();
                final hi = (p - lo) * _span > 0.5 ? lo + 1 : lo;
                final near = {
                  for (var n = lo - 2; n <= hi + 2; n++) widget.idAt(n),
                };
                _pages.removeWhere((id, _) => !near.contains(id));
                final built = <Object>{};
                // Keyed by page, so the page swiped in carries on as the open
                // one, just as it was drawn.
                Widget? at(int n) {
                  final id = widget.idAt(n);
                  final hidden = n < lo || n > hi;
                  if (hidden && !_built.contains(id)) {
                    _buildLater(id);
                    return null;
                  }
                  built.add(id);
                  return Transform.translate(
                    key: ValueKey(id),
                    offset: Offset(x + n * _span, 0),
                    child: Offstage(
                      offstage: n < lo || n > hi,
                      // Only the open page takes taps and keyboard focus.
                      child: IgnorePointer(
                        ignoring: n != 0,
                        child: ExcludeFocus(
                          excluding: n != 0,
                          child: RepaintBoundary(child: _page(n)),
                        ),
                      ),
                    ),
                  );
                }

                final children = [
                  for (var n = lo - 1; n <= hi + 1; n++) ?at(n),
                ];
                _built = built;
                return Stack(fit: StackFit.expand, children: children);
              },
            ),
          ),
        );
      },
    );
  }
}

/// Sideways drags over [child], for turning its pages.
///
/// Laid over the page rather than around it, so it hears of a finger moving
/// before anything on the page does: a text field (which on Android takes
/// any sideways drag that starts on its text, to move the cursor) can't
/// swallow the swipe. Taps, a pen (which takes its stroke the moment it
/// lands), a selected photo (which takes the finger after a few pixels) and
/// scrolling up and down still go to the page.
class _SwipeLayer extends StatelessWidget {
  const _SwipeLayer({
    required this.child,
    this.devices,
    this.onStart,
    this.onUpdate,
    this.onEnd,
    this.onCancel,
  });

  final Widget child;

  /// The pointers that may swipe (null: all).
  final Set<PointerDeviceKind>? devices;
  final GestureDragStartCallback? onStart;
  final GestureDragUpdateCallback? onUpdate;
  final GestureDragEndCallback? onEnd;
  final GestureDragCancelCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned.fill(
          child: RawGestureDetector(
            // Over all of it, the desk between two sliding pages included,
            // yet the page under it still gets the finger too.
            behavior: HitTestBehavior.translucent,
            gestures: {
              HorizontalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    HorizontalDragGestureRecognizer
                  >(
                    () => HorizontalDragGestureRecognizer(debugOwner: this),
                    (r) => r
                      ..supportedDevices = devices
                      ..gestureSettings = settings
                      ..onStart = onStart
                      ..onUpdate = onUpdate
                      ..onEnd = onEnd
                      ..onCancel = onCancel,
                  ),
            },
          ),
        ),
      ],
    );
  }
}

/// A day's heading with the page style's drawn touches over it.
class _HeaderDeco extends StatelessWidget {
  const _HeaderDeco({required this.look, required this.weekday, required this.child});
  final ExportLook? look;
  final int weekday;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l = look;
    if (l == null || !HeaderDecoPainter.wants(l)) return child;
    return Stack(children: [
      child,
      Positioned.fill(
          child: IgnorePointer(child: CustomPaint(painter: HeaderDecoPainter(l, weekday, dark: Palette.dark)))),
    ]);
  }
}
