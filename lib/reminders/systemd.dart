import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import 'delivery.dart';
import 'plan.dart';
import 'reminders.dart';

/// Runs [exe] with [args] and gives its result, like [Process.run].
typedef CommandRunner = Future<ProcessResult> Function(String exe, List<String> args);

/// Linux: each reminder is a transient systemd user timer that runs
/// `notify-send` at its time, so reminders come with the app closed (until
/// the session ends; what was lost then is caught up on the next start).
///
/// The timer touches a marker file named by the reminder's id as it shows
/// it, which tells a shown reminder from one lost with the session.
///
/// Where notify-send can wait for a click (0.7.10 on), the timer waits, and
/// a tapped reminder starts the app (or shows the running one, which is
/// single-instance) with `--open-day=` its day.
class SystemdScheduler implements ReminderDelivery {
  SystemdScheduler._(this._markers, this._app, this._onTap, [CommandRunner? run])
      : _run = run ?? Process.run;

  /// For tests: markers kept in [markers]; a tap runs [app] (none: taps do
  /// nothing). [run] stands in for [Process.run], to fake systemd.
  @visibleForTesting
  SystemdScheduler.at(Directory markers,
      {String? app, void Function(String? payload)? onTap, CommandRunner? run})
      : this._(markers, app, onTap, run);

  /// Runs a command to its end (what [Process.run] does).
  final CommandRunner _run;

  static const _prefix = 'nfa04-calendar-reminder-';
  final Directory _markers;

  /// The program a tapped reminder starts, if taps can be told.
  final String? _app;

  /// Gets the day of a reminder the running app showed and that was tapped.
  final void Function(String? payload)? _onTap;

  /// A scheduler when this is Linux with a systemd user session and
  /// notify-send (not in a sandbox without them, say), else null. [onTap]
  /// gets the day of a reminder tapped while the app runs.
  static Future<SystemdScheduler?> detect(
      {void Function(String? payload)? onTap}) async {
    if (kIsWeb || !Platform.isLinux) return null;
    try {
      final session = await Process.run('systemctl', ['--user', 'show-environment']);
      if (session.exitCode != 0) return null;
      final notify = await Process.run('notify-send', ['--help']);
      if (notify.exitCode != 0) return null;
      final canWait = '${notify.stdout}'.contains('--action');
      final dir = Directory(
          p.join((await getApplicationSupportDirectory()).path, 'reminders-shown'));
      await dir.create(recursive: true);
      return SystemdScheduler._(
          dir, canWait ? Platform.resolvedExecutable : null, onTap);
    } catch (e) {
      return null; // A command is missing.
    }
  }

  @override
  bool get firesWhenClosed => true;

  @override
  Future<bool> wasShown(int id) => File(p.join(_markers.path, '$id')).exists();

  @override
  Future<void> replaceAll(List<DueReminder> coming) async {
    // Only what changed: a unit's name holds the reminder's time and text.
    final have = await _units();
    final want = {for (final r in coming) _unit(r): r};
    final gone = have.where((u) => !want.containsKey(u) && !u.contains('-test-'));
    await _stop(gone);
    for (final e in want.entries) {
      if (!have.contains(e.key)) await _start(e.key, e.value);
    }
    await _prune();
  }

  @override
  Future<void> addAll(List<DueReminder> coming) async {
    final have = await _units();
    for (final r in coming) {
      final u = _unit(r);
      if (!have.contains(u)) await _start(u, r);
    }
  }

  @override
  Future<void> cancelAll() async => _stop(await _units());

  @override
  Future<void> show(DueReminder r) async {
    await File(p.join(_markers.path, '${r.id}')).create();
    if (_app == null) {
      final done = await _run('notify-send', _notifyArgs(r));
      if (done.exitCode != 0) throw StateError('notify-send: ${done.stderr}');
      return;
    }
    // Waits for the click without holding up the caller.
    final shown = await Process.start('notify-send', [_openAction, ..._notifyArgs(r)]);
    unawaited(shown.stdout.transform(systemEncoding.decoder).join().then((out) {
      if (out.trim() == 'default') _onTap?.call(r.payload);
    }));
  }

  /// Clicking the notification itself is its "default" action.
  String get _openAction => '--action=default=${tr('Open')}';

  @override
  Future<void> test(DueReminder r) =>
      _start('${_prefix}test-${DateTime.now().millisecondsSinceEpoch}', r);

  String _unit(DueReminder r) =>
      '$_prefix${r.id}-${reminderId('${r.at.millisecondsSinceEpoch}|${r.title}|${r.body}').toRadixString(36)}';

  List<String> _notifyArgs(DueReminder r) => [
        '--app-name=${tr('Calendar')}',
        '--icon=x-office-calendar',
        '--',
        r.title,
        r.body,
      ];

  Future<void> _start(String unit, DueReminder r) async {
    final at = r.at.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final when = '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}:${two(at.second)} UTC';
    final marker = p.join(_markers.path, '${r.id}');
    final app = _app;
    final command = app == null
        ? ['notify-send', ..._notifyArgs(r)]
        : [
            '/bin/sh', '-c', _tapScript, 'sh', //
            marker, _openAction, app, Reminders.openDayArgument + r.payload,
            ..._notifyArgs(r),
          ];
    final result = await _run('systemd-run', [
      '--user',
      '--quiet',
      '--collect',
      '--unit=$unit',
      '--on-calendar=$when',
      '--timer-property=AccuracySec=1s',
      if (app == null) ...[
        // The marker only once the notification went out.
        '--property=Type=oneshot',
        '--property=ExecStartPost=touch "${_quoted(marker)}"',
      ] else
        // Runs as long as the notification waits for a click.
        '--property=Type=exec',
      '--',
      // systemd expands ${VAR} in the command; "$$" is a plain "$".
      for (final a in command) a.replaceAll(r'$', r'$$'),
    ]);
    if (result.exitCode != 0) {
      debugPrint('Reminder timer not started: ${result.stderr}');
    }
  }

  /// Marks the reminder shown, shows it, and starts the app if it is
  /// clicked. Arguments: marker, open action, app, its argument, then
  /// notify-send's.
  static const _tapScript = r'''
marker=$1 action=$2 app=$3 day=$4
shift 4
touch "$marker"
if [ "$(notify-send "$action" "$@")" = default ]; then exec "$app" "$day"; fi
''';

  static String _quoted(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll(r'$', r'$$');

  Future<Set<String>> _units() async {
    final r = await _run('systemctl', [
      '--user', 'list-units', '--all', '--plain', '--no-legend', '--type=timer',
      '$_prefix*',
    ]);
    if (r.exitCode != 0) return {};
    return {
      for (final line in (r.stdout as String).split('\n'))
        if (line.trim().isNotEmpty)
          line.trim().split(RegExp(r'\s+')).first.replaceFirst(RegExp(r'\.timer$'), ''),
    };
  }

  Future<void> _stop(Iterable<String> units) async {
    if (units.isEmpty) return;
    await _run('systemctl', ['--user', 'stop', for (final u in units) '$u.timer']);
  }

  /// Markers older than two days are no longer needed.
  Future<void> _prune() async {
    final old = DateTime.now().subtract(const Duration(days: 2));
    await for (final f in _markers.list()) {
      if (f is File && (await f.lastModified()).isBefore(old)) await f.delete();
    }
  }
}
