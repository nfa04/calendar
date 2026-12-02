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
  // Like the tests above this one uses real timers, set far ahead so nothing
  // is shown, and removes its own. The faked-systemd group below covers the
  // same on every run.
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

  group('with a faked systemd', () {
    late Directory dir;
    late FakeSystemd systemd;
    late SystemdScheduler s;
    final at = DateTime.now().add(const Duration(days: 2));
    DueReminder make(int id, {String? title}) => DueReminder(
        id: id, at: at, title: title ?? 'Fake test $id', body: 'never shown', day: at);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('reminders');
      systemd = FakeSystemd();
      s = SystemdScheduler.at(dir, run: systemd.run);
    });
    tearDown(() => dir.delete(recursive: true));

    test('replaceAll starts the new units and stops those no longer wanted', () async {
      final a = make(1), b = make(2), c = make(3);
      await s.replaceAll([a, b]);
      expect(systemd.timers, hasLength(2));
      final first = {...systemd.timers};
      await s.replaceAll([b, c]);
      expect(systemd.timers, hasLength(2));
      final kept = first.where(systemd.timers.contains);
      expect(kept.single, contains('-2-'));
      expect(systemd.timers.where((u) => u.contains('-3-')), hasLength(1));
      expect(systemd.timers.where((u) => u.contains('-1-')), isEmpty);
      expect(systemd.started, hasLength(3), reason: 'b is not started twice');
      expect(systemd.stopped, hasLength(1));
    });

    test('replaceAll with the same list does nothing', () async {
      await s.replaceAll([make(1), make(2)]);
      systemd.started.clear();
      await s.replaceAll([make(1), make(2)]);
      expect(systemd.started, isEmpty);
      expect(systemd.stopped, isEmpty);
    });

    test('a changed reminder is a new unit and the old one is stopped', () async {
      await s.replaceAll([make(1, title: 'old')]);
      await s.replaceAll([make(1, title: 'new')]);
      expect(systemd.timers, hasLength(1));
      expect(systemd.stopped, hasLength(1));
    });

    test('replaceAll leaves a test unit and foreign units alone', () async {
      systemd.timers.add('nfa04-calendar-reminder-test-123');
      systemd.timers.add('other-thing');
      await s.replaceAll([make(1)]);
      expect(systemd.timers, contains('nfa04-calendar-reminder-test-123'));
      expect(systemd.timers, contains('other-thing'));
      expect(systemd.stopped, isEmpty);
    });

    test('addAll starts only what is missing and never stops a unit', () async {
      final a = make(1), b = make(2), c = make(3);
      await s.replaceAll([a, b]);
      final before = {...systemd.timers};
      // [b] exists, [a] is not in the list, [c] is new.
      await s.addAll([b, c]);
      expect(systemd.timers, hasLength(3));
      expect(systemd.timers, containsAll(before));
      expect(systemd.stopped, isEmpty);
      // The same list again makes no duplicates.
      final after = {...systemd.timers};
      systemd.started.clear();
      await s.addAll([b, c]);
      expect(systemd.timers, after);
      expect(systemd.started, isEmpty);
      expect(systemd.stopped, isEmpty);
    });

    test('cancelAll stops every reminder unit but not other units', () async {
      systemd.timers.add('other-thing');
      await s.replaceAll([make(1), make(2)]);
      await s.cancelAll();
      expect(systemd.timers, {'other-thing'});
    });

    test('the timer is started at the right time, with the text escaped', () async {
      final r = DueReminder(
          id: 7, at: DateTime.utc(2030, 1, 2, 3, 4, 5), title: r'Pay $HOME', body: 'x', day: at);
      await s.replaceAll([r]);
      final args = systemd.commands.firstWhere((c) => c.first == 'systemd-run');
      expect(args, contains('--on-calendar=2030-01-02 03:04:05 UTC'));
      expect(args, contains(r'Pay $$HOME'));
      expect(args, contains('--property=Type=oneshot'));
    });

    test('a failed systemd-run is not fatal and starts nothing', () async {
      systemd.failStart = true;
      await s.replaceAll([make(1)]);
      await s.addAll([make(2)]);
      expect(systemd.timers, isEmpty);
    });

    test('a failed list is read as no units, and stops nothing', () async {
      await s.replaceAll([make(1)]);
      systemd.failList = true;
      await s.replaceAll([make(2)]);
      expect(systemd.stopped, isEmpty);
      await s.cancelAll();
      expect(systemd.stopped, isEmpty);
    });

    test('a marker tells a shown reminder, and old markers are pruned', () async {
      expect(await s.wasShown(9), isFalse);
      await File('${dir.path}/9').create();
      await File('${dir.path}/10').create();
      await File('${dir.path}/10')
          .setLastModified(DateTime.now().subtract(const Duration(days: 3)));
      expect(await s.wasShown(9), isTrue);
      await s.replaceAll([]);
      expect(await s.wasShown(9), isTrue);
      expect(await s.wasShown(10), isFalse);
    });
  });
}

/// Just enough of systemd for [SystemdScheduler]: the transient timers that
/// `systemd-run --unit=` adds (starting a name that exists fails, as in
/// systemd), that `systemctl stop` removes, and that
/// `systemctl list-units` reports, by glob, one per line.
class FakeSystemd {
  final timers = <String>{};
  final started = <String>[];
  final stopped = <String>[];
  final commands = <List<String>>[];
  bool failStart = false;
  bool failList = false;

  Future<ProcessResult> run(String exe, List<String> args) async {
    commands.add([exe, ...args]);
    ProcessResult result(int code, [String out = '', String err = '']) =>
        ProcessResult(0, code, out, err);
    if (exe == 'systemd-run') {
      if (failStart) return result(1, '', 'Failed to start');
      final unit = args.firstWhere((a) => a.startsWith('--unit=')).substring(7);
      if (!timers.add(unit)) return result(1, '', 'Unit $unit.timer already exists');
      started.add(unit);
      return result(0);
    }
    if (exe == 'systemctl' && args.contains('list-units')) {
      if (failList) return result(1, '', 'Failed to connect to bus');
      final glob = RegExp(
          '^${RegExp.escape(args.last).replaceAll(r'\*', '.*')}\$');
      final lines = [
        for (final u in timers)
          if (glob.hasMatch('$u.timer'))
            '$u.timer loaded active waiting /usr/bin/notify-send',
      ];
      return result(0, lines.isEmpty ? '' : '${lines.join('\n')}\n');
    }
    if (exe == 'systemctl' && args.contains('stop')) {
      for (final a in args.skip(2)) {
        final unit = a.replaceFirst(RegExp(r'\.timer$'), '');
        if (timers.remove(unit)) stopped.add(unit);
      }
      return result(0);
    }
    return result(127, '', 'unexpected command $exe');
  }
}
