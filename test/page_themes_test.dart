import 'dart:io';
import 'dart:typed_data';

import 'package:calendar_masha/effects_settings.dart';
import 'package:calendar_masha/export/pdf_export.dart';
import 'package:calendar_masha/page_themes.dart';
import 'package:calendar_masha/photos.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'package:image/image.dart' as im;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _jpeg() {
  final img = im.Image(width: 600, height: 300);
  for (final px in img) {
    px..r = 40 + px.x * 0.3..g = 140 + px.y * 0.2..b = 120 + px.x * 0.2;
  }
  return Uint8List.fromList(im.encodeJpg(img));
}

void main() {
  testWidgets('a week falls back on its month, and removing frees the photo',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('themes');
      addTearDown(() => deleteTempDir(dir));
      final store = await PlannerStore.open(path: '${dir.path}/t.db');
      await PhotoBook.instance.attach(store);
      await ThemeBook.instance.attach(store);
      final themes = ThemeBook.instance;
      final monday = DateTime(2026, 11, 23); // its Thursday is in November
      final week = [weekScope(monday), monthScopeOfWeek(monday)];
      expect(monthScopeOfWeek(monday), 'month-2026-11');
      // A week spanning two months belongs to the one its Thursday is in.
      expect(monthScopeOfWeek(DateTime(2026, 11, 30)), 'month-2026-12');
      expect(themes.resolve(week), isNull);

      await themes.set('month-2026-11', _jpeg(), 2);
      expect(themes.resolve(week)!.aspect, 2);
      final monthId = themes.resolve(week)!.photoId;

      await themes.set(weekScope(monday), _jpeg(), 2);
      expect(themes.resolve(week)!.photoId, isNot(monthId));

      // Pictures live in the photo store but on no page.
      expect(PhotoBook.instance.on('2026-11-23'), isEmpty);
      expect(PhotoBook.instance.on(themeSection), hasLength(2));

      // Changing a picture replaces it.
      await themes.set('month-2026-11', _jpeg(), 2);
      expect(PhotoBook.instance.on(themeSection), hasLength(2));

      // Removing the week's own falls back on the month's again.
      await themes.clear(weekScope(monday));
      expect(themes.resolve(week)!.photoId, isNot(monthId)); // the replaced one
      expect(PhotoBook.instance.on(themeSection), hasLength(1));

      // Survives a restart.
      await themes.attach(store);
      await PhotoBook.instance.attach(store);
      expect(themes.resolve(week), isNotNull);
    });
  });

  for (final style in ThemeStyle.values) {
    test('the PDF takes a ${style.name} picture', () async {
      final jpeg = _jpeg();
      final pdf = NotebookPdf(
        font: File('assets/fonts/DejaVuSans.ttf').readAsBytesSync(),
        thinFont: File('assets/fonts/DejaVuSans-ExtraLight.ttf').readAsBytesSync(),
        page: const Size(520, 780),
        source: ExportSource(
          events: (_) => const [],
          note: (_) => '',
          dayColor: (_) => null,
          ink: (_) => const [],
          photos: (_) => const [],
          weekArt: (_) => ExportArt(jpeg, 2, style),
          monthArt: (_, _) => ExportArt(jpeg, 2, style),
        ),
      )
        ..addWeek(DateTime(2026, 11, 23))
        ..addMonth(2026, 11);
      final bytes = await pdf.save();
      expect(bytes.length, greaterThan(1000));
      final out = Platform.environment['PDF_OUT'];
      if (out != null) File('$out-${style.name}.pdf').writeAsBytesSync(bytes);
    });
  }
}
