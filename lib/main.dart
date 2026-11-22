import 'package:flutter/material.dart';

import 'calendar/caldav_provider.dart';
import 'font_settings.dart';
import 'ink_book.dart';
import 'storage/planner_store.dart';
import 'theme_settings.dart';
import 'week_spread.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await PlannerStore.open();
  final notes = Notes(store, await store.loadNotes());
  final dayColors = await store.loadDayColors();
  await CalDavProvider.instance.load();
  await FontSettings.instance.load();
  await ThemeSettings.instance.load();
  await InkSettings.instance.load();
  await InkBook.instance.attach(store);
  runApp(CalendarApp(store: store, notes: notes, dayColors: dayColors));
}

class CalendarApp extends StatelessWidget {
  const CalendarApp({
    super.key,
    required this.store,
    required this.notes,
    required this.dayColors,
  });

  final PlannerStore store;
  final Notes notes;
  final Map<String, int> dayColors;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([FontSettings.instance, ThemeSettings.instance]),
      builder: (context, _) => MaterialApp(
        title: 'Calendar',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeSettings.instance.mode,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        // Tell the notebook palette which brightness is showing; rebuilt
        // with every theme change, before the pages are built.
        builder: (context, child) {
          Palette.dark = Theme.of(context).brightness == Brightness.dark;
          return child!;
        },
        home: WeekPlannerScreen(store: store, notes: notes, dayColors: dayColors),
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
      fontFamily: FontSettings.instance.selectedFamily,
      useMaterial3: true,
    );
  }
}
