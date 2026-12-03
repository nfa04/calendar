import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// A button on a [Problem] besides its main one.
@immutable
class ProblemAction {
  const ProblemAction(this.label, this.run);
  final String label;
  final Future<void> Function() run;
}

/// How bad a [Problem] is, for the status line.
enum ProblemLevel {
  /// No connection: things wait and saved copies are shown. Grey.
  offline,

  /// Something failed and she should know: red, with the reason.
  problem,
}

/// One thing that went wrong and that she should see until it is fixed.
@immutable
class Problem {
  const Problem({
    required this.id,
    required this.source,
    required this.message,
    this.level = ProblemLevel.problem,
    this.detail,
    this.actionLabel,
    this.action,
    this.dismissible = true,
    this.since,
    this.extraActions = const [],
  });

  /// Stable key: reporting the same id again replaces the entry instead of
  /// adding one, so a failure that repeats shows once.
  final String id;

  /// Where it came from, e.g. 'calendar', 'notes', 'reminders', 'startup'.
  /// [ProblemCenter.clearSource] clears all of one source at once.
  final String source;

  /// Plain words, already translated with tr(): what happened and what it
  /// means for her ("Your notes for 3 March could not be saved.").
  final String message;

  final ProblemLevel level;

  /// Technical details (the exception text), shown on request / copyable.
  final String? detail;

  /// One button, e.g. tr('Try again'), and what it does.
  final String? actionLabel;
  final Future<void> Function()? action;

  /// Whether she may close it. Things she must act on (signed out) aren't.
  final bool dismissible;

  /// When it first happened; set by [ProblemCenter.report].
  final DateTime? since;

  /// More buttons, shown in the details and in Settings (not on the status
  /// line itself), e.g. "Discard" next to "Try again".
  final List<ProblemAction> extraActions;

  Problem _at(DateTime t) => Problem(
        id: id,
        source: source,
        message: message,
        level: level,
        detail: detail,
        actionLabel: actionLabel,
        action: action,
        dismissible: dismissible,
        since: t,
        extraActions: extraActions,
      );
}

/// Every problem the app knows about right now. Each `catch` that hides
/// something she should know reports here; the status line on the book and
/// the Problems list in Settings show it. A problem stays until its cause
/// clears (the code that reported it calls [clear]) or she dismisses it.
class ProblemCenter extends ChangeNotifier {
  ProblemCenter._();
  static final ProblemCenter instance = ProblemCenter._();

  /// Replaceable in tests.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  final _all = <String, Problem>{};

  /// What "Try again" does for a problem that has no action of its own:
  /// the open book re-reads the calendar. Set by the screen showing events.
  Future<void> Function()? retryCalendar;

  /// Newest first; problems before offline notices.
  List<Problem> get active {
    final list = _all.values.toList()
      ..sort((a, b) {
        if (a.level != b.level) return b.level.index - a.level.index;
        return b.since!.compareTo(a.since!);
      });
    return list;
  }

  /// Adds [p], or replaces the entry with the same id (keeping its first
  /// [Problem.since]).
  void report(Problem p) {
    final old = _all[p.id];
    _all[p.id] = p._at(old?.since ?? now());
    if (kDebugMode) debugPrint('Problem [${p.source}] ${p.message} ${p.detail ?? ''}');
    _changed();
  }

  /// The cause is gone.
  void clear(String id) {
    if (_all.remove(id) != null) _changed();
  }

  void clearSource(String source) {
    final before = _all.length;
    _all.removeWhere((_, p) => p.source == source);
    if (_all.length != before) _changed();
  }

  bool _waiting = false;

  /// Tells the status line, after the frame if one is being built, laid out
  /// or painted: an error caught there (reported through [report]) would
  /// otherwise rebuild it mid-frame and add "Build scheduled during frame".
  void _changed() {
    if (!_midFrame) return notifyListeners();
    if (_waiting) return;
    _waiting = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _waiting = false;
      notifyListeners();
    });
  }

  static bool get _midFrame {
    try {
      return SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks;
    } on FlutterError {
      return false; // no Flutter binding (plain Dart tests)
    }
  }

  /// She closed it.
  void dismiss(String id) => clear(id);

  @visibleForTesting
  void reset() {
    _all.clear();
    notifyListeners();
  }
}

/// The app's clock. Everything that needs "today" asks here, so tests can
/// move it (set [now]; reset with [reset]).
class AppClock {
  static DateTime Function() now = DateTime.now;

  @visibleForTesting
  static void reset() => now = DateTime.now;
}

/// Whether the online calendars can be reached, for the status line: the
/// code that reads or sends calls [markOffline] when there is no connection
/// and [markOnline] when a read worked. After [longOffline] without a
/// connection it counts as a problem rather than a quiet grey note.
class ConnectionStatus extends ChangeNotifier {
  ConnectionStatus._();
  static final ConnectionStatus instance = ConnectionStatus._();

  static const longOffline = Duration(minutes: 10);

  DateTime? _offlineSince;
  DateTime? _lastOk;

  /// When the connection was first found missing; null while it works.
  DateTime? get offlineSince => _offlineSince;

  /// When events were last read from the server.
  DateTime? get lastOk => _lastOk;

  bool get offline => _offlineSince != null;

  /// Offline for [longOffline] or more.
  bool get isLong =>
      _offlineSince != null && AppClock.now().difference(_offlineSince!) >= longOffline;

  void markOffline() {
    if (_offlineSince != null) return;
    _offlineSince = AppClock.now();
    notifyListeners();
  }

  void markOnline() {
    final changed = _offlineSince != null;
    _offlineSince = null;
    _lastOk = AppClock.now();
    if (changed) notifyListeners();
  }

  @visibleForTesting
  void reset() {
    _offlineSince = null;
    _lastOk = null;
    notifyListeners();
  }
}
