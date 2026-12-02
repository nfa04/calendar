import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import '../l10n.dart';
import '../problems.dart';
import 'plan.dart';

/// How reminders reach the screen on this device. The same reminders are
/// planned everywhere; only the delivery differs.
abstract class ReminderDelivery {
  /// The id of the settings' test reminder.
  static const testId = 0x7ffffff0;

  /// Whether reminders come with the app closed (else only while it's open).
  bool get firesWhenClosed;

  /// Replaces the reminders waiting to be shown with [coming] (all in the
  /// future).
  Future<void> replaceAll(List<DueReminder> coming);

  /// Schedules [coming] besides the reminders waiting (one with the same id
  /// is replaced), cancelling nothing: for a plan that is not sure of every
  /// calendar, where a waiting reminder may belong to one that failed.
  Future<void> addAll(List<DueReminder> coming);

  /// Removes every waiting reminder.
  Future<void> cancelAll();

  /// Shows [r] now.
  Future<void> show(DueReminder r);

  /// Shows [r] at its time, besides the waiting reminders (the settings'
  /// test button).
  Future<void> test(DueReminder r);

  /// Whether a reminder handed over earlier for a time now past was really
  /// shown (it may have been lost, with the session say).
  Future<bool> wasShown(int id);
}

/// flutter_local_notifications, set up for every platform it runs on.
class NotificationPlugin {
  NotificationPlugin._();
  static final NotificationPlugin instance = NotificationPlugin._();

  final plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _usable = false;

  /// Sets the plugin up once; returns whether notifications can be shown at
  /// all here (an old browser can't). [onTap] gets the tapped one's payload.
  Future<bool> init(void Function(String? payload) onTap) async {
    if (_ready) return _usable;
    _ready = true;
    try {
      _usable = await plugin.initialize(
            settings: InitializationSettings(
              android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
              // Permission is asked for separately, not on start-up.
              iOS: const DarwinInitializationSettings(
                requestAlertPermission: false,
                requestBadgePermission: false,
                requestSoundPermission: false,
              ),
              macOS: const DarwinInitializationSettings(
                requestAlertPermission: false,
                requestBadgePermission: false,
                requestSoundPermission: false,
              ),
              linux: LinuxInitializationSettings(defaultActionName: tr('Open')),
              windows: const WindowsInitializationSettings(
                appName: 'Calendar',
                appUserModelId: 'org.nfa04.calendar',
                guid: '6f1d8c2a-4b7e-4e39-a5d0-93c2b8e17f45',
              ),
              web: const WebInitializationSettings(),
            ),
            onDidReceiveNotificationResponse: (r) => onTap(r.payload),
          ) ??
          false;
    } catch (e) {
      debugPrint('Notifications unavailable: $e');
    }
    if (_usable) await _openedFrom(onTap);
    return _usable;
  }

  /// Passes on the notification the app was opened from, if any. Linux
  /// can't tell (notifications there don't launch the app).
  Future<void> _openedFrom(void Function(String? payload) onTap) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) return;
    try {
      final launch = await plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        onTap(launch!.notificationResponse?.payload);
      }
    } on UnimplementedError {
      // Not on this platform: the app just opens normally.
    }
  }

  /// Whether notifications are allowed now, without ever asking (so no
  /// dialog). Where nothing needs asking, and when it can't be told, true.
  Future<bool> isAllowed() async {
    try {
      final ios = plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) return (await ios.checkPermissions())?.isEnabled ?? false;
      final mac = plugin.resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin>();
      if (mac != null) return (await mac.checkPermissions())?.isEnabled ?? false;
      final android = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) return await android.areNotificationsEnabled() ?? false;
    } catch (e) {
      debugPrint('Notification permission check: $e');
      return false;
    }
    return true;
  }

  /// Asks to show notifications where that needs asking; returns whether
  /// they are allowed. On the web only call it from a tap.
  Future<bool> requestPermission() async {
    try {
      final ios = plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        return await ios.requestPermissions(alert: true, sound: true) ?? false;
      }
      final mac = plugin.resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin>();
      if (mac != null) {
        return await mac.requestPermissions(alert: true, sound: true) ?? false;
      }
      final android = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        return await android.requestNotificationsPermission() ?? false;
      }
      final web = plugin.resolvePlatformSpecificImplementation<
          WebFlutterLocalNotificationsPlugin>();
      if (web != null) {
        return await web.requestNotificationsPermission() ?? false;
      }
    } catch (e) {
      debugPrint('Notification permission: $e');
      return false;
    }
    return true; // Linux and Windows don't ask.
  }

  NotificationDetails get details => NotificationDetails(
        android: AndroidNotificationDetails(
          'reminders',
          tr('Reminders'),
          channelDescription: tr('Reminders of events in your calendar accounts'),
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.reminder,
        ),
        iOS: const DarwinNotificationDetails(),
        macOS: const DarwinNotificationDetails(),
        linux: const LinuxNotificationDetails(
          category: LinuxNotificationCategory.presence,
        ),
      );

  Future<void> show(DueReminder r) => plugin.show(
        id: r.id,
        title: r.title,
        body: r.body,
        notificationDetails: details,
        payload: r.payload,
      );
}

/// The system keeps the reminders and shows them on time, app closed or
/// not: iOS, Android, macOS.
class SystemScheduler implements ReminderDelivery {
  SystemScheduler(this._n);
  final NotificationPlugin _n;

  @override
  bool get firesWhenClosed => true;

  @override
  Future<bool> wasShown(int id) async => true;

  Future<bool> _canBeExact() async {
    try {
      return await _n.plugin
              .resolvePlatformSpecificImplementation<
                  AndroidFlutterLocalNotificationsPlugin>()
              ?.canScheduleExactNotifications() ??
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> addAll(List<DueReminder> coming) async {
    final exact = await _canBeExact();
    for (final r in coming) {
      await _schedule(r, exact);
    }
  }

  @override
  Future<void> replaceAll(List<DueReminder> coming) async {
    // Not cancelAll: a replan must not take back a test reminder waiting.
    for (final p in await _n.plugin.pendingNotificationRequests()) {
      if (p.id != ReminderDelivery.testId) await _n.plugin.cancel(id: p.id);
    }
    final exact = await _canBeExact();
    for (final r in coming) {
      await _schedule(r, exact);
    }
  }

  Future<void> _schedule(DueReminder r, bool exact) => _n.plugin.zonedSchedule(
        id: r.id,
        title: r.title,
        body: r.body,
        // An instant; the device's time zone doesn't matter.
        scheduledDate: tz.TZDateTime.from(r.at, tz.UTC),
        notificationDetails: _n.details,
        androidScheduleMode: exact
            ? AndroidScheduleMode.exactAllowWhileIdle
            : AndroidScheduleMode.inexactAllowWhileIdle,
        payload: r.payload,
      );

  @override
  Future<void> cancelAll() => _n.plugin.cancelAllPendingNotifications();

  @override
  Future<void> show(DueReminder r) => _n.show(r);

  @override
  Future<void> test(DueReminder r) async {
    // Exact alarms may be refused (Android 12); then an inexact one, and
    // failing that the reminder is shown at its time from the open app.
    try {
      await _schedule(r, await _canBeExact());
    } catch (e) {
      debugPrint('Test reminder not scheduled: $e');
      final wait = r.at.difference(DateTime.now());
      Timer(wait.isNegative ? Duration.zero : wait, () => _n.show(r).catchError((Object e) => debugPrint('Test reminder not shown: $e')));
    }
  }
}

/// The open app shows each reminder when it is due: Windows (where waiting
/// notifications can't be taken back without an MSIX install), the web, and
/// Linux without a systemd user session.
class InAppTimer implements ReminderDelivery {
  InAppTimer(this._n, {required this.onShown, @visibleForTesting this.showWith});
  final NotificationPlugin _n;

  /// For tests: shows in place of the notification plugin.
  final Future<void> Function(DueReminder)? showWith;

  /// Called for each reminder shown, so it is not shown again.
  final void Function(DueReminder) onShown;

  List<DueReminder> _coming = [];
  Timer? _timer;

  @override
  bool get firesWhenClosed => false;

  @override
  Future<bool> wasShown(int id) async => false;

  @override
  Future<void> replaceAll(List<DueReminder> coming) async {
    _coming = [...coming]..sort((a, b) => a.at.compareTo(b.at));
    _arm();
  }

  @override
  Future<void> addAll(List<DueReminder> coming) async {
    final ids = {for (final r in coming) r.id};
    await replaceAll([..._coming.where((r) => !ids.contains(r.id)), ...coming]);
  }

  @override
  Future<void> cancelAll() async {
    _coming = [];
    _timer?.cancel();
  }

  // Wakes at least once a minute: a long timer would run late after the
  // computer slept.
  void _arm() {
    _timer?.cancel();
    if (_coming.isEmpty) return;
    var wait = _coming.first.at.difference(DateTime.now());
    if (wait > const Duration(minutes: 1)) wait = const Duration(minutes: 1);
    if (wait.isNegative) wait = Duration.zero;
    _timer = Timer(wait, _due);
  }

  Future<void> _due() async {
    final now = DateTime.now();
    while (_coming.isNotEmpty && !_coming.first.at.isAfter(now)) {
      final r = _coming.removeAt(0);
      if (now.difference(r.at) <= ReminderRules.grace) {
        try {
          await show(r);
          onShown(r);
          ProblemCenter.instance.clear('reminders-show');
        } catch (e) {
          // Not remembered as shown: the next plan tries again while it is
          // still within the grace time.
          debugPrint('Reminder not shown: $e');
          ProblemCenter.instance.report(Problem(
            id: 'reminders-show',
            source: 'reminders',
            message: tr('A reminder could not be shown.'),
            detail: '$e',
          ));
        }
      }
    }
    _arm();
  }

  @override
  Future<void> show(DueReminder r) => (showWith ?? _n.show)(r);

  @override
  Future<void> test(DueReminder r) async {
    final wait = r.at.difference(DateTime.now());
    Timer(wait.isNegative ? Duration.zero : wait, () async {
      try {
        await show(r);
      } catch (e) {
        debugPrint('Test reminder not shown: $e');
      }
    });
  }
}
