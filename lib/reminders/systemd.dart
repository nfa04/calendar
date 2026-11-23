import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import 'delivery.dart';
import 'plan.dart';

/// Linux: each reminder is a transient systemd user timer that runs
/// `notify-send` at its time, so reminders come with the app closed (until
/// the session ends; what was lost then is caught up on the next start).
///
/// After sending, the timer touches a marker file named by the reminder's
/// id, which tells a shown reminder from one lost with the session.
class SystemdScheduler implements ReminderDelivery {
  SystemdScheduler._(this._markers);

  /// For tests: markers kept in [markers].
  @visibleForTesting
  SystemdScheduler.at(Directory markers) : this._(markers);

  static const _prefix = 'nfa04-calendar-reminder-';
  final Directory _markers;

  /// A scheduler when this is Linux with a systemd user session and
  /// notify-send (not in a sandbox without them, say), else null.
  static Future<SystemdScheduler?> detect() async {
    if (kIsWeb || !Platform.isLinux) return null;
    try {
      final session = await Process.run('systemctl', ['--user', 'show-environment']);
      if (session.exitCode != 0) return null;
      final notify = await Process.run('notify-send', ['--version']);
      if (notify.exitCode != 0) return null;
      final dir = Directory(
          p.join((await getApplicationSupportDirectory()).path, 'reminders-shown'));
      await dir.create(recursive: true);
      return SystemdScheduler._(dir);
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
  Future<void> cancelAll() async => _stop(await _units());

  @override
  Future<void> show(DueReminder r) async {
    await Process.run('notify-send', _notifyArgs(r));
    await File(p.join(_markers.path, '${r.id}')).create();
  }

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
    final result = await Process.run('systemd-run', [
      '--user',
      '--quiet',
      '--collect',
      '--unit=$unit',
      '--on-calendar=$when',
      '--timer-property=AccuracySec=1s',
      // The marker only once the notification went out.
      '--property=Type=oneshot',
      '--property=ExecStartPost=touch "${_quoted(marker)}"',
      '--',
      'notify-send',
      // systemd expands ${VAR} in the command; "$$" is a plain "$".
      for (final a in _notifyArgs(r)) a.replaceAll(r'$', r'$$'),
    ]);
    if (result.exitCode != 0) {
      debugPrint('Reminder timer not started: ${result.stderr}');
    }
  }

  static String _quoted(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll(r'$', r'$$');

  Future<Set<String>> _units() async {
    final r = await Process.run('systemctl', [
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
    await Process.run('systemctl', ['--user', 'stop', for (final u in units) '$u.timer']);
  }

  /// Markers older than two days are no longer needed.
  Future<void> _prune() async {
    final old = DateTime.now().subtract(const Duration(days: 2));
    await for (final f in _markers.list()) {
      if (f is File && (await f.lastModified()).isBefore(old)) await f.delete();
    }
  }
}
