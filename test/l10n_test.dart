import 'package:calendar_masha/l10n.dart';
import 'package:calendar_masha/l10n_de.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => L10n.setLocale(const Locale('en')));

  test('dates and times read the same everywhere', () {
    final d = DateTime(2026, 3, 14, 14, 5);
    expect(shortDate(d), 'Sat, Mar 14, 2026');
    L10n.setLocale(const Locale('de'));
    expect(shortDate(d), 'Sa, 14. März 2026');
    expect(timeOf(d), '14:05');
    L10n.use24h = false;
    addTearDown(() => L10n.use24h = true);
    expect(timeOf(d), '2:05 PM');
    expect(hourMinute(0, 30), '12:30 AM');
    expect(hourMinute(12, 0), '12:00 PM');
  });

  test('English is the fallback and the source', () {
    L10n.setLocale(const Locale('fr'));
    expect(tr('Settings'), 'Settings');
    expect(monthNames[2], 'March');
    expect(monthDay(DateTime(2026, 3, 14)), 'March 14');
  });

  test('German translates text, names and dates', () {
    L10n.setLocale(const Locale('de'));
    expect(tr('Settings'), 'Einstellungen');
    expect(tr('Saved {name}', {'name': 'a.pdf'}), 'a.pdf gespeichert');
    expect(tr('Not in the table'), 'Not in the table');
    expect(monthDay(DateTime(2026, 3, 14)), '14. März');
    expect(dayNames[0], 'Montag');
    expect(shortMonth(3), 'März');
  });

  test('placeholders survive translation', () {
    final holes = RegExp(r'\{(\w+)\}');
    deStrings.forEach((en, de) {
      expect(
        holes.allMatches(de).map((m) => m.group(1)).toSet(),
        holes.allMatches(en).map((m) => m.group(1)).toSet(),
        reason: en,
      );
    });
  });
}
