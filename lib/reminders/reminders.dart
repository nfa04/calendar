import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' show DartPluginRegistrant, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:workmanager/workmanager.dart' show Workmanager;

import '../calendar/accounts.dart';
import '../calendar/calendar_service.dart';
import '../calendar/device_calendar_provider.dart';
import '../calendar/offline_calendar.dart';
import '../l10n.dart';
import '../problems.dart';
import '../storage/planner_store.dart';
import '../storage/secrets.dart';
import 'background_task.dart';
import 'delivery.dart';
import 'plan.dart';
import 'systemd.dart';

/// Where events come from (the device's calendars, or one account), whose
/// reminders come either from this app or from the source's own app (the
/// system Calendar app, Google Calendar, …).
class ReminderSource {
  const ReminderSource(this.key, this.label);

  /// [ReminderSource.device], or the account's key.
  final String key;
  final String label;

  static const device = 'device';

  /// Accounts remind from this app unless chosen otherwise; the device's
  /// calendars from the system's Calendar app, which does so already.
  static bool fromAppByDefault(String key) => key != device;
}

/// Shows the reminders of events as notifications, the same way on every
/// platform (see [ReminderRules]); only the delivery differs (see
/// [ReminderDelivery]).
///
/// For each [ReminderSource] the user chooses whether this app reminds, or
/// the source's own app. The plan is made again when the app starts or comes
/// back, when an event, calendar or account changes, every hour while the
/// app is open, and on iOS and Android from a background task.
class Reminders extends ChangeNotifier with WidgetsBindingObserver {
  Reminders._()
      : events = null,
        readFailed = null,
        inAppRead = null,
        backgroundTask = const WorkmanagerTask(taskName, reminderTask);
  static final Reminders instance = Reminders._();

  /// For tests: [delivery] and [events] (with the calendars) in place of
  /// the device's and the calendar accounts'.
  @visibleForTesting
  Reminders.withSources({
    required ReminderDelivery delivery,
    required this.events,
    this.debounce = const Duration(seconds: 2),
    this.readFailed,
    this.inAppRead,
    this.backgroundTask = const NoBackgroundTask(),
  }) {
    _delivery = delivery;
    _setUp = Future.value(delivery);
  }

  /// The system's hourly task on iOS and Android.
  final BackgroundTask backgroundTask;

  /// Where tests get events from; null for the calendars.
  @visibleForTesting
  final Future<(List<CalendarEvent>, List<CalendarInfo>)> Function(
      DateTime from, DateTime to)? events;

  /// For tests: whether the read just made failed, with saved events
  /// standing in (see [CalendarService.readEvents]).
  @visibleForTesting
  final bool Function()? readFailed;

  /// For tests: in place of the calendars read in the app, after the
  /// permission was asked for (unlike [events], which skips the asking).
  @visibleForTesting
  final Future<(List<CalendarEvent>, List<CalendarInfo>, bool)> Function(
      DateTime from, DateTime to)? inAppRead;

  /// How long [changed] waits for more changes before planning.
  Duration debounce = const Duration(seconds: 2);

  /// The background task's name, and on iOS its BGTaskScheduler id (also in
  /// AppDelegate.swift and Info.plist).
  static const taskName = 'org.nfa04.calendar.reminders';

  static String _fromAppKey(String source) => 'reminders_from_app_$source';
  static const _askedKey = 'reminder_permission_asked';

  ReminderDelivery? _delivery;
  Future<ReminderDelivery?>? _setUp;
  final _ledger = _Ledger();
  Timer? _debounce, _hourly;
  Future<void> _running = Future.value();

  /// The day of an event whose reminder was tapped, for the planner to open.
  final opened = ValueNotifier<DateTime?>(null);

  /// How reminders are delivered here; null until set up, or when this
  /// device can't show notifications.
  ReminderDelivery? get delivery => _delivery;

  static bool get _mobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// The device's calendars (where there are) and every account set up.
  List<ReminderSource> get sources => [
        if (!kIsWeb && events == null && DeviceCalendarProvider().isAvailable)
          ReminderSource(ReminderSource.device, tr("This device's calendars")),
        for (final a in CalendarAccounts.instance.set) ReminderSource(a.key, a.title),
      ];

  /// The accounts with events to remind of: those set up, and those that must
  /// sign in again, whose saved events are still shown (a Google account is
  /// not [CalendarAccount.isSet] then).
  static List<CalendarAccount> get _known => [
        for (final a in CalendarAccounts.instance.slots)
          if (a.isSet || a.needsSignIn) a,
      ];

  /// The source of the events of [calendarId].
  static String sourceOf(String calendarId) =>
      CalendarAccounts.instance.owner(calendarId)?.key ?? ReminderSource.device;

  /// Whether this app reminds of [source]'s events (else its own app does).
  Future<bool> fromApp(String source) async =>
      (await SharedPreferences.getInstance()).getBool(_fromAppKey(source)) ??
      ReminderSource.fromAppByDefault(source);

  /// Whether this app reminds of any source's events.
  Future<bool> enabled() async {
    for (final s in sources) {
      if (await fromApp(s.key)) return true;
    }
    for (final a in _known) {
      if (await fromApp(a.key)) return true;
    }
    return events != null; // tests: decided per event
  }

  /// Sets everything up at app start and makes the first plan.
  Future<void> start() async {
    if (await _deliveryHere() == null) return;
    WidgetsBinding.instance.addObserver(this);
    CalendarAccounts.instance.addListener(changed);
    CalendarOutbox.instance.sent.addListener(changed);
    CalendarService.onEventsChanged = changed;
    _hourly = Timer.periodic(const Duration(hours: 1), (_) => changed());
    if (await enabled()) await _registerTask();
    await _keepRunningIfReminding();
    changed();
  }

  /// Chooses whether this app reminds of [source]'s events. Choosing this
  /// app asks for permission (on the web this must come from a tap); returns
  /// whether notifications may be shown (true when not choosing this app).
  Future<bool> setFromApp(String source, bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_fromAppKey(source), on);
    notifyListeners();
    var allowed = true;
    if (on) {
      allowed = await NotificationPlugin.instance.requestPermission();
      await p.setBool(_askedKey, true);
      await _permissionResult(allowed);
    }
    if (await enabled()) {
      await _registerTask();
    } else if (_mobile) {
      await backgroundTask.cancel();
    }
    await _keepRunningIfReminding();
    await reschedule();
    return allowed;
  }

  /// Shows a reminder in ten seconds through the real delivery. Asks for
  /// permission first (it comes from a tap); returns whether it's allowed.
  Future<bool> sendTest() async {
    final d = await _deliveryHere();
    if (d == null) return false;
    final allowed = await NotificationPlugin.instance.requestPermission();
    await _permissionResult(allowed);
    if (!allowed) return false;
    final now = DateTime.now();
    await d.test(DueReminder(
      id: ReminderDelivery.testId,
      at: now.add(const Duration(seconds: 10)),
      title: tr('Test reminder'),
      body: tr('Reminders work on this device.'),
      day: DateTime(now.year, now.month, now.day),
    ));
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) changed();
  }

  /// Something may have changed: plans again shortly (bursts of changes,
  /// like a sync, are planned once).
  void changed() {
    _debounce?.cancel();
    _debounce = Timer(debounce, () => reschedule());
  }

  /// Plans the reminders again from the calendars and hands them to the
  /// delivery; reminders missed within the grace time are shown now.
  ///
  /// In the app, events come through [CalendarService] (saved events when
  /// offline, waiting changes included). In the background they are read from
  /// the servers directly, so the outbox is only ever sent by the app; for what
  /// can't be read there, the saved events stand in and the reminders already
  /// waiting are kept.
  Future<void> reschedule({bool background = false}) {
    // One at a time: two plans at once would both show a missed reminder.
    final run = _running.then((_) => _reschedule(background));
    _running = run.catchError((_) {});
    return run;
  }

  Future<void> _reschedule(bool background) async {
    final d = await _deliveryHere();
    if (d == null) return;
    try {
      if (!await enabled()) {
        await d.cancelAll();
        return;
      }
      final now = DateTime.now();
      final from = DateTime(now.year, now.month, now.day);
      final to = from.add(ReminderRules.horizon + const Duration(days: 1));
      final source = this.events;
      final (List<CalendarEvent>, List<CalendarInfo>, bool) read;
      if (source != null) {
        final r = await source(from, to);
        read = (r.$1, r.$2, readFailed?.call() ?? false);
      } else if (background) {
        read = await _readInBackground(from, to);
      } else {
        // The web may only ask from a tap: there the settings ask.
        if (!kIsWeb) await _askOnce();
        read = await (inAppRead ?? _readInApp)(from, to);
      }
      final (all, calendars, partial) = read;
      final mine = <String, bool>{};
      final events = <CalendarEvent>[];
      for (final e in all) {
        final s = sourceOf(e.calendarId);
        if (mine[s] ??= await fromApp(s)) events.add(e);
      }
      await _loadLedger();
      final due = planReminders(
        events,
        now: now,
        delivered: await _ledger.delivered(d, now),
        defaults: {
          for (final c in calendars)
            if (c.defaultReminders != null) c.id: c.defaultReminders!,
        },
      );
      // Remembered as shown only once it really was.
      Object? failed;
      for (final r in due.where((r) => !r.at.isAfter(now))) {
        try {
          await d.show(r);
          _ledger.shown(r);
        } catch (e) {
          failed = e;
          debugPrint('Reminder not shown: $e');
        }
      }
      if (failed != null) {
        ProblemCenter.instance.report(Problem(
          id: 'reminders-show',
          source: 'reminders',
          message: tr('A reminder could not be shown.'),
          detail: '$failed',
        ));
      } else {
        ProblemCenter.instance.clear('reminders-show');
      }
      // When a read failed and only the saved copy answered for a calendar,
      // it may not cover every day, and the waiting reminders can't be told
      // by calendar: they are left alone rather than cancelled, but the new
      // ones are still scheduled, so one calendar that always fails never
      // stops the others' reminders (the next plan after a good read sorts
      // out any that are out of date).
      final coming = [for (final r in due) if (r.at.isAfter(now)) r];
      if (partial) {
        await d.addAll(coming);
      } else {
        await d.replaceAll(coming);
      }
      if (d.firesWhenClosed) _ledger.handedOver(coming);
      await _ledger.save(now);
      ProblemCenter.instance.clear('reminders-plan');
    } catch (e) {
      debugPrint('Reminders not planned: $e');
      ProblemCenter.instance.report(Problem(
        id: 'reminders-plan',
        source: 'reminders',
        message: tr('Reminders could not be planned. Your events are fine; reminders may be missing.'),
        detail: '$e',
      ));
    }
  }

  /// Loads the record of shown reminders; one that can't be read is
  /// started afresh (a reminder may then show twice) and she is told.
  Future<void> _loadLedger() async {
    try {
      await _ledger.load();
      ProblemCenter.instance.clear('reminders-ledger');
    } catch (e) {
      debugPrint('Reminder record reset: $e');
      _ledger.reset();
      try {
        await _ledger.save(DateTime.now());
      } catch (_) {}
      ProblemCenter.instance.report(Problem(
        id: 'reminders-ledger',
        source: 'reminders',
        message: tr('The record of shown reminders was damaged and was reset. A reminder may show twice.'),
        detail: '$e',
      ));
    }
  }

  // --- Setup -----------------------------------------------------------------

  /// The delivery for this device (made once).
  Future<ReminderDelivery?> _deliveryHere() => _setUp ??= () async {
        final n = NotificationPlugin.instance;
        final usable = await n.init(_open);
        // On Linux notify-send needs no plugin; a tap starts the app.
        final ReminderDelivery? d = await SystemdScheduler.detect(onTap: _open) ??
            (!usable
                ? null
                : switch (defaultTargetPlatform) {
                    _ when kIsWeb => InAppTimer(n, onShown: _shownInApp),
                    TargetPlatform.iOS ||
                    TargetPlatform.android ||
                    TargetPlatform.macOS =>
                      SystemScheduler(n),
                    _ => InAppTimer(n, onShown: _shownInApp),
                  });
        _delivery = d;
        notifyListeners();
        return d;
      }();

  /// Remembers a reminder the open app showed (in turn with planning, which
  /// reads and writes the same record).
  void _shownInApp(DueReminder r) {
    _running = _running.then((_) async {
      await _loadLedger();
      _ledger.shown(r);
      await _ledger.save(DateTime.now());
    }).catchError((_) {});
  }

  /// What a tapped reminder on Linux starts the app with, before the day.
  static const openDayArgument = '--open-day=';

  /// Linux: a tapped reminder starts the app with [openDayArgument] in
  /// [args], or, when it is running already, passes the day on to it.
  void listenForOpens(List<String> args) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return;
    for (final a in args) {
      if (a.startsWith(openDayArgument)) _open(a.substring(openDayArgument.length));
    }
    _linuxApp.setMethodCallHandler((c) async {
      if (c.method == 'open') _open(c.arguments as String?);
    });
  }

  void _open(String? payload) {
    final d = payload == null ? null : DateTime.tryParse(payload);
    if (d == null) return;
    opened.value = d;
    if (_linux) unawaited(_callLinuxApp('show')); // it may be hidden
  }

  /// The Linux window's side (linux/runner/my_application.cc).
  static const _linuxApp = MethodChannel('org.nfa04.calendar/app');
  static bool get _linux => !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  Future<void> _callLinuxApp(String method, [Object? args]) async {
    try {
      await _linuxApp.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Tests, or a runner without the channel.
    } on PlatformException catch (e) {
      debugPrint('Window: $e');
    }
  }

  /// Linux reminding from the open app (no systemd, in a Flatpak say):
  /// closing the window only hides it, so the reminders still come.
  bool get runsInBackground => _linux && _delivery is InAppTimer;

  /// Keeps the app running without its window while it reminds; in a
  /// Flatpak also asks the desktop to start it hidden at login.
  Future<void> _keepRunningIfReminding() async {
    if (!runsInBackground) return;
    final on = await enabled();
    await _callLinuxApp('keepRunning', on);
    if (!Platform.environment.containsKey('FLATPAK_ID')) return;
    final p = await SharedPreferences.getInstance();
    // Never asked while it doesn't remind (asking can show a dialog).
    if (!on && !(p.getBool(_autostartKey) ?? false)) return;
    await p.setBool(_autostartKey, on);
    await _callLinuxApp('runInBackground', {
      'autostart': on,
      'reason': tr('To remind you of events when its window is closed'),
    });
  }

  static const _autostartKey = 'reminders_autostart';

  /// Asks for permission the first time there is something to remind of.
  Future<void> _askOnce() async {
    final p = await SharedPreferences.getInstance();
    if (p.getBool(_askedKey) ?? false) {
      // Refused before: only looks (asking again could show the system
      // dialog out of nowhere); it may have been allowed in the system
      // settings since. Asking again comes from a tap (settings).
      if (p.getBool(_deniedKey) ?? false) {
        if (await NotificationPlugin.instance.isAllowed()) await _permissionResult(true);
      }
      return;
    }
    await p.setBool(_askedKey, true);
    await _permissionResult(await NotificationPlugin.instance.requestPermission());
  }

  static const _deniedKey = 'reminder_permission_denied';

  /// Keeps what the permission question answered: a lasting problem while
  /// notifications are not allowed.
  Future<void> _permissionResult(bool allowed) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(_deniedKey, !allowed);
    } catch (_) {}
    if (allowed) {
      ProblemCenter.instance.clear('reminders-permission');
      return;
    }
    // iOS and macOS have a page for it; elsewhere only the message.
    final url = kIsWeb
        ? null
        : switch (defaultTargetPlatform) {
            TargetPlatform.iOS => 'app-settings:',
            TargetPlatform.macOS =>
              'x-apple.systempreferences:com.apple.Notifications-Settings.extension',
            _ => null,
          };
    ProblemCenter.instance.report(Problem(
      id: 'reminders-permission',
      source: 'reminders',
      message: tr('Reminders are off: notifications are not allowed'),
      actionLabel: url == null ? null : tr('Open settings'),
      action: url == null ? null : () async {
        await launchUrl(Uri.parse(url));
      },
      dismissible: false,
    ));
  }

  /// The events shown in the app (saved ones when offline), and the
  /// calendars for their default reminders.
  /// The last is whether a read failed and saved events stood in.
  Future<(List<CalendarEvent>, List<CalendarInfo>, bool)> _readInApp(
      DateTime from, DateTime to) async {
    final r = await CalendarService.instance.readEvents(from, to);
    final events = r.events;
    List<CalendarInfo> calendars;
    try {
      calendars = await CalendarService.instance.listCalendars();
    } catch (_) {
      calendars = const []; // Only the defaults are missed.
    }
    return (events, calendars, r.problem != null);
  }

  /// The events of the sources this app reminds of, straight from the
  /// servers and the device, without the calendars the user switched off.
  /// The last is whether something could not be read: one account or calendar
  /// failing must not stop the others' reminders, nor cancel its own.
  Future<(List<CalendarEvent>, List<CalendarInfo>, bool)> _readInBackground(
      DateTime from, DateTime to) async {
    final events = <CalendarEvent>[];
    final calendars = <CalendarInfo>[];
    var partial = false;
    // What the device saved is the best there is for what can't be read.
    Future<void> addSaved(CalendarAccount a, bool Function(CalendarEvent) wanted) async {
      try {
        events.addAll((await a.provider.savedEvents(from, to)).where(wanted));
      } catch (e) {
        debugPrint('Reminders: no saved events of ${a.key}: $e');
      }
    }

    for (final a in _known) {
      if (!await fromApp(a.key)) continue;
      try {
        calendars.addAll(await a.provider.inner.listCalendars());
        events.addAll(await a.provider.inner.listEvents(from, to));
      } on PartialReadException catch (e) {
        partial = true;
        events.addAll(e.events);
        await addSaved(a, (s) => e.failedCalendars.contains(s.calendarId));
      } catch (e) {
        partial = true;
        debugPrint('Reminders: could not read ${a.key}: $e');
        await addSaved(a, (_) => true);
      }
    }
    if (await fromApp(ReminderSource.device)) {
      final device = DeviceCalendarProvider();
      if (device.isAvailable && await device.hasAccess()) {
        try {
          events.addAll(await device.listEvents(from, to));
        } catch (e) {
          partial = true;
          debugPrint('Reminders: could not read the device calendars: $e');
        }
      }
    }
    final visible = <CalendarEvent>[];
    for (final e in events) {
      if (await CalendarService.instance.isCalendarVisible(e.calendarId)) visible.add(e);
    }
    return (visible, calendars, partial);
  }

  Future<void> _registerTask() async {
    if (!_mobile) return;
    try {
      await backgroundTask.register();
    } catch (e) {
      debugPrint('Background reminder task not registered: $e');
    }
  }

  @override
  void dispose() {
    _hourly?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}

/// What became of the reminders, kept across restarts so none is shown
/// twice: those shown by the app, and those handed to a delivery that shows
/// them by itself (with their times).
class _Ledger {
  static const _key = 'reminder_ledger';
  Map<int, int> _shown = {}, _handed = {};

  /// Reads the record afresh: the background task may have written it.
  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final raw = p.getString(_key);
    final m = raw == null ? const {} : jsonDecode(raw) as Map<String, dynamic>;
    Map<int, int> read(Object? o) => {
          for (final e in ((o as Map?) ?? const {}).entries)
            int.parse(e.key as String): (e.value as num).toInt(),
        };
    _shown = read(m['s']);
    _handed = read(m['h']);
  }

  void reset() {
    _shown = {};
    _handed = {};
  }

  void shown(DueReminder r) => _shown[r.id] = r.at.millisecondsSinceEpoch;

  void handedOver(List<DueReminder> rs) {
    for (final r in rs) {
      _handed[r.id] = r.at.millisecondsSinceEpoch;
    }
  }

  /// Ids of reminders already shown: by the app, or handed over and, by
  /// now, shown by [d].
  Future<Set<int>> delivered(ReminderDelivery d, DateTime now) async => {
        ..._shown.keys,
        for (final e in _handed.entries)
          if (e.value <= now.millisecondsSinceEpoch && await d.wasShown(e.key)) e.key,
      };

  /// Saves, forgetting what is too old to be shown again anyway.
  Future<void> save(DateTime now) async {
    final old = now.subtract(const Duration(days: 2)).millisecondsSinceEpoch;
    _shown.removeWhere((_, at) => at < old);
    _handed.removeWhere((_, at) => at < old);
    Map<String, int> write(Map<int, int> m) => {for (final e in m.entries) '${e.key}': e.value};
    await (await SharedPreferences.getInstance())
        .setString(_key, jsonEncode({'s': write(_shown), 'h': write(_handed)}));
  }
}

/// Runs in the background on iOS and Android (a separate isolate, the app's
/// screens not started): loads the accounts and plans the reminders again.
@pragma('vm:entry-point')
void reminderTask() {
  Workmanager().executeTask((task, _) async {
    DartPluginRegistrant.ensureInitialized();
    L10n.setLocale(PlatformDispatcher.instance.locale);
    OfflineCalendar.sendsWaiting = false;
    try {
      CalendarOutbox.instance.attach(await PlannerStore.open());
      Secrets.instance.useSystem();
      await CalendarAccounts.instance.load();
      await Reminders.instance.reschedule(background: true);
    } catch (e) {
      debugPrint('Background reminders failed: $e');
    }
    return true;
  });
}
