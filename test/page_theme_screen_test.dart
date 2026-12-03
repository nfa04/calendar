import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/calendar/calendar_service.dart';
import 'package:calendar_masha/calendar/unsupported_calendar_provider.dart';
import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/font_settings.dart';
import 'package:calendar_masha/ink_book.dart';
import 'package:calendar_masha/main.dart';
import 'package:calendar_masha/notes_book.dart';
import 'package:calendar_masha/page_themes.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:calendar_masha/theme_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:image/image.dart' as im;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final style in ThemeStyle.values) {
    testWidgets('the open week wears its month\'s picture as a ${style.name}',
        (tester) async {
      CalendarService.instance = CalendarService(const UnsupportedCalendarProvider());
      SharedPreferences.setMockInitialValues({'theme_style': style.name});
      late CalendarApp app;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('theme_screen');
        addTearDown(() => deleteTempDir(dir));
        final store = await PlannerStore.open(path: '${dir.path}/p.db');
        final notes = Notes(store, {});
        await FontSettings.instance.load();
        await ThemeSettings.instance.load();
        await InkSettings.instance.load();
        await EffectsSettings.instance.load();
        await InkBook.instance.attach(store);
        await PhotoBook.instance.attach(store);
        await NotesBook.instance.attach(store);
        await ThemeBook.instance.attach(store);
        final img = im.Image(width: 400, height: 200);
        final now = DateTime.now();
        await ThemeBook.instance.set(monthScope(now.year, now.month),
            Uint8List.fromList(im.encodeJpg(img)), 2);
        app = CalendarApp(store: store, notes: notes, dayColors: const {});
      });
      tester.view.devicePixelRatio = 2.625;
      tester.view.physicalSize = const Size(1600 * 2.625 / 2, 2560 * 2.625 / 2);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();

      // Month 4 weeks may straddle, but today's week has today's month or
      // the Thursday's; skip the assertion if they differ.
      final monday = DateTime.now().subtract(Duration(days: DateTime.now().weekday - 1));
      if (monthScopeOfWeek(monday) ==
          monthScope(DateTime.now().year, DateTime.now().month)) {
        expect(find.byType(ThemePicture), findsOneWidget);
      }

      // The sheet offers it.
      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Page picture'));
      await tester.pumpAndSettle();
      expect(find.text('This week'), findsOneWidget);
      expect(find.text('Header strip'), findsOneWidget);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    });
  }
}
