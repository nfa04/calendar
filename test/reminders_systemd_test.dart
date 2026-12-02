import 'dart:io';

import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/systemd.dart';
import 'package:flutter_test/flutter_test.dart';

/// Real systemd timers and a real desktop notification, so only on request:
/// REMINDER_SYSTEMD_TEST=1 flutter test test/reminders_systemd_test.dart
void main() {
  final run = Platform.isLinux && Platform.environment['REMINDER_SYSTEMD_TEST'] == '1';

  test('a timer shows the reminder and leaves a marker', () async {
    final dir = await Directory.systemTemp.createTemp('reminders');
    final s = SystemdScheduler.at(dir);
    final at = DateTime.now().add(const Duration(seconds: 3));
    final r = DueReminder(
        id: 4242, at: at, title: r'Test reminder: $HOME "50%"', body: 'from the test', day: at);
    final gone = DueReminder(
        id: 4243, at: at.add(const Duration(hours: 1)), title: 'never', body: '', day: at);
    await s.replaceAll([r, gone]);
    await s.replaceAll([r]); // drops [gone], keeps [r]
    expect(await s.wasShown(r.id), isFalse);
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(await s.wasShown(r.id), isTrue);
    expect(await s.wasShown(gone.id), isFalse);
    final left = await Process.run('systemctl',
        ['--user', 'list-units', '--all', '--plain', '--no-legend', 'nfa04-calendar-reminder-*']);
    expect((left.stdout as String).trim(), isEmpty);
    await dir.delete(recursive: true);
  }, skip: !run, timeout: const Timeout(Duration(seconds: 30)));

  test('a clickable reminder waits for the click', () async {
    final dir = await Directory.systemTemp.createTemp('reminders');
    final s = SystemdScheduler.at(dir, app: '/bin/true');
    final at = DateTime.now().add(const Duration(seconds: 3));
    final r = DueReminder(
        id: 4244, at: at, title: r'Click test: $HOME "50%"', body: 'from the test', day: at);
    await s.replaceAll([r]);
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(await s.wasShown(r.id), isTrue);
    final waiting = await Process.run('systemctl',
        ['--user', 'list-units', '--plain', '--no-legend', '--state=active', 'nfa04-calendar-reminder-*.service']);
    expect((waiting.stdout as String).trim(), isNotEmpty);
    await Process.run('systemctl', ['--user', 'stop', 'nfa04-calendar-reminder-*.service']);
    await dir.delete(recursive: true);
  }, skip: !run, timeout: const Timeout(Duration(seconds: 30)));
  // SystemdScheduler runs systemctl and systemd-run directly (there is no
  // command runner to fake), so like the tests above this one uses real
  // timers, set far ahead so nothing is shown, and removes its own.
  test('addAll starts only what is missing and never stops a unit', () async {
    final dir = await Directory.systemTemp.createTemp('reminders');
    final s = SystemdScheduler.at(dir);
    Future<Set<String>> timers() async {
      final r = await Process.run('systemctl', [
        '--user', 'list-units', '--all', '--plain', '--no-legend', '--type=timer',
        'nfa04-calendar-reminder-424*',
      ]);
      return {
        for (final l in (r.stdout as String).split('\n'))
          if (l.trim().isNotEmpty) l.trim().split(RegExp(r'\s+')).first,
      };
    }

    final at = DateTime.now().add(const Duration(days: 2));
    DueReminder make(int id) =>
        DueReminder(id: id, at: at, title: 'Add test $id', body: 'never shown', day: at);
    final a = make(4245), b = make(4246), c = make(4247);
    try {
      await s.replaceAll([a, b]);
      final before = await timers();
      expect(before, hasLength(2));
      // [b] exists, [a] is not in the list (a calendar that failed to read),
      // [c] is new.
      await s.addAll([b, c]);
      final after = await timers();
      expect(after, hasLength(3));
      expect(after, containsAll(before), reason: 'nothing existing is stopped');
      // The same list again makes no duplicates.
      await s.addAll([b, c]);
      expect(await timers(), after);
    } finally {
      await Process.run('systemctl', ['--user', 'stop', 'nfa04-calendar-reminder-424*.timer']);
      await dir.delete(recursive: true);
    }
  }, skip: !run, timeout: const Timeout(Duration(seconds: 30)));
}
