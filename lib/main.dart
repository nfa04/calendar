import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show kIsWeb, kDebugMode, FlutterError, debugPrint;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_setup.dart';
import 'calendar/accounts.dart';
import 'calendar/google_calendar_provider.dart';
import 'calendar/offline_calendar.dart';
import 'effects_settings.dart';
import 'font_settings.dart';
import 'ink_book.dart';
import 'install_hint.dart';
import 'notebook_choice.dart';
import 'notes_book.dart';
import 'onboarding.dart';
import 'page_themes.dart';
import 'problems.dart';
import 'reminders/reminders.dart';
import 'settings_page.dart';
import 'photos.dart';
import 'storage/planner_store.dart';
import 'storage/secrets.dart';
import 'sync/adapters.dart';
import 'sync/google_sync_backend.dart';
import 'sync/sync_engine.dart';
import 'theme_settings.dart';
import 'week_spread.dart';
import 'l10n.dart';

Future<void> main(List<String> args) async {
  // Errors nobody caught go to the problem centre (and still print in debug).
  runZonedGuarded(() => _start(args), _reportUncaught);
}

void _reportUncaught(Object error, StackTrace stack) {
  ProblemCenter.instance.report(Problem(
    id: 'app-${error.runtimeType}',
    source: 'app',
    message: tr('Something went wrong in the app.'),
    detail: '$error\n$stack',
  ));
  if (kDebugMode) debugPrint('Uncaught: $error\n$stack');
}

/// Hooks for errors the framework or the platform catches.
void installErrorHandlers() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    // Keeps the default printing (red screen / console) in debug.
    if (previous != null) {
      previous(details);
    } else {
      FlutterError.presentError(details);
    }
    _reportUncaught(details.exception, details.stack ?? StackTrace.empty);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _reportUncaught(error, stack);
    return true;
  };
}

Future<void> _start(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  installErrorHandlers();
  try {
    await _startApp(args);
  } catch (e, st) {
    // Never touches the database: it is the likely cause.
    runApp(StartupErrorApp(error: '$e\n$st'));
  }
}

Future<void> _startApp(List<String> args) async {
  // Linux: started (or shown) by a tapped reminder.
  Reminders.instance.listenForOpens(args);
  // Touches come at the screen's sampling rate, not once a frame: resampled,
  // a page dragged along moves evenly instead of in small jerks.
  GestureBinding.instance.resamplingEnabled = true;
  final store = await PlannerStore.open();
  final notes = Notes(store, await store.loadNotes());
  final dayColors = await store.loadDayColors();
  Secrets.instance.useSystem();
  await CalendarAccounts.instance.load();
  CalendarOutbox.instance.attach(store);
  await FontSettings.instance.load();
  await ThemeSettings.instance.load();
  await EffectsSettings.instance.load();
  await InkSettings.instance.load();
  await InkBook.instance.attach(store);
  await PhotoBook.instance.attach(store);
  await NotesBook.instance.attach(store);
  await ThemeBook.instance.attach(store);
  await setUpSync(store, notes, dayColors);
  // The notebook lives in the first account that is set up.
  SyncEngine.instance.backend = AutoSyncBackend.of(
      () => [for (final a in CalendarAccounts.instance.slots) a.sync]);
  SyncEngine.instance.ask = () async {
    final context = _navigator.currentContext;
    if (context != null) await askWhichNotebook(context);
  };
  String? signInProblem;
  if (kIsWeb) {
    // Google sign-in leaves the page: save the last few keystrokes and
    // strokes first. And finish one Google has just sent us back from
    // (before the welcome check: an account added counts as welcomed).
    GoogleCalendarProvider.beforeWebSignIn = () async {
      await notes.flush();
      await InkBook.instance.flush();
    };
    signInProblem = await AccountSetup.finishGoogleWeb();
  }
  final welcome = await Onboarding.needed();
  runApp(CalendarApp(
      store: store,
      notes: notes,
      dayColors: dayColors,
      welcome: welcome,
      // The welcome shows it on its own page; anywhere else, a message.
      signInProblem: welcome ? signInProblem : null));
  if (signInProblem != null && !welcome) {
    final text = signInProblem;
    WidgetsBinding.instance.addPostFrameCallback((_) => _messenger.currentState
        ?.showSnackBar(SnackBar(
            content: Text(text), duration: const Duration(seconds: 10))));
  }
  unawaited(_announceChristmas(firstLaunch: welcome));
  // Not awaited: the first schedule needs the calendars, which can be slow.
  unawaited(Reminders.instance.start());
}

/// A small note, on the first few launches, that the Christmas page style exists. Someone on their
/// very first launch has nothing to be told about what is new.
Future<void> _announceChristmas({required bool firstLaunch}) async {
  const key = 'christmas_style_note_shown';
  const times = 3;
  final p = await SharedPreferences.getInstance();
  final shown = p.getInt(key) ?? 0;
  if (shown >= times) return;
  // A first launch has nothing to be told about what is new.
  await p.setInt(key, firstLaunch ? times : shown + 1);
  if (firstLaunch) return;
  WidgetsBinding.instance.addPostFrameCallback((_) => _messenger.currentState
      ?.showSnackBar(SnackBar(
          content: Text(tr('New: a Christmas page style. Find it in Settings.')),
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
              label: tr('Try now'),
              onPressed: () => _navigator.currentState?.push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()))),
          duration: const Duration(seconds: 8))));
}

/// For messages from before any screen is up (a failed Google sign-in).
final _messenger = GlobalKey<ScaffoldMessengerState>();
final _navigator = GlobalKey<NavigatorState>();

class CalendarApp extends StatelessWidget {
  const CalendarApp({
    super.key,
    required this.store,
    required this.notes,
    required this.dayColors,
    this.welcome = false,
    this.signInProblem,
  });

  final PlannerStore store;
  final Notes notes;
  final Map<String, int> dayColors;

  /// Whether this is the first launch, which starts with the welcome.
  final bool welcome;

  /// A browser Google sign-in that failed just before this start, for the
  /// welcome to show.
  final String? signInProblem;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [FontSettings.instance, ThemeSettings.instance, EffectsSettings.instance]),
      builder: (context, _) => MaterialApp(
        scaffoldMessengerKey: _messenger,
        navigatorKey: _navigator,
        onGenerateTitle: (_) => tr('Calendar'),
        supportedLocales: supportedLanguages,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        debugShowCheckedModeBanner: false,
        themeMode: ThemeSettings.instance.mode,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        // Tell the notebook palette which brightness is showing; rebuilt
        // with every theme change, before the pages are built.
        builder: (context, child) {
          Palette.dark = Theme.of(context).brightness == Brightness.dark;
          L10n.setLocale(Localizations.localeOf(context));
          L10n.setClock(MediaQuery.alwaysUse24HourFormatOf(context));
          // A new language or clock rebuilds everything, so no screen keeps
          // old text.
          return KeyedSubtree(
              key: ValueKey((L10n.lang, L10n.use24h)),
              // A tap beside a selected photo lets go of it.
              child: PhotoDeselect(child: child!));
        },
        home: InstallHintGate(
          child: OnboardingGate(
            show: welcome,
            problem: signInProblem,
            child: WeekPlannerScreen(store: store, notes: notes, dayColors: dayColors),
          ),
        ),
      ),
    );
  }

  ThemeData _theme(Brightness b) {
    final dark = b == Brightness.dark;
    final bg = dark ? const Color(0xFF121214) : Colors.white;
    return ThemeData(
      brightness: b,
      colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.grey, brightness: b, surface: bg),
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      fontFamily: FontSettings.instance.themeFamily,
      useMaterial3: true,
    );
  }
}

/// Shown when the app could not start: a plain message and the details to
/// copy. It touches no storage.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.error});
  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('The app could not start.'),
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w300)),
                    const SizedBox(height: 12),
                    Text(tr(
                        'Your calendar and notes are not changed. Copy the details and send them to the person who made the app.')),
                    const SizedBox(height: 16),
                    Flexible(
                      child: SingleChildScrollView(
                        child: SelectableText(error, style: const TextStyle(fontSize: 12)),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Clipboard.setData(ClipboardData(text: error)),
                      child: Text(tr('Copy details')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
