import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'clock_stub.dart' if (dart.library.js_interop) 'clock_web.dart';
import 'l10n_de.dart';
import 'l10n_de_app.dart';
import 'l10n_de_calendar.dart';
import 'l10n_de_problems.dart';

/// Languages the app is translated into. English is the source language: the
/// English text itself is the lookup key, so a missing translation simply
/// shows English.
const supportedLanguages = [Locale('en'), Locale('de')];

class L10n {
  L10n._();

  static String lang = 'en';

  /// Called whenever the app's locale is resolved.
  static void setLocale(Locale locale) {
    lang = locale.languageCode;
  }

  static bool get isGerman => lang == 'de';

  /// Whether times show as 14:30 rather than 2:30 PM: as the device is set,
  /// where it says (phones and tablets); computers keep to 24 hours, as
  /// they don't reliably tell.
  static bool use24h = true;

  /// Called with the app's media query whenever it changes.
  static void setClock(bool alwaysUse24HourFormat) {
    // A browser never passes on the device's 24-hour switch (Flutter then
    // always says 12 hours), so there the language and region decide.
    if (kIsWeb) {
      use24h = (_browser24h ??= browserUses24h()) ?? lang != 'en';
      return;
    }
    use24h = switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => alwaysUse24HourFormat,
      _ => true,
    };
  }

  static bool? _browser24h;
}

/// A time of day as the device shows it: "09:00" or "9:00 AM".
String hourMinute(int hour, int minute) {
  final mm = minute.toString().padLeft(2, '0');
  if (L10n.use24h) return '${hour.toString().padLeft(2, '0')}:$mm';
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  return '$h12:$mm ${hour < 12 ? 'AM' : 'PM'}';
}

/// The time of [d], as [hourMinute].
String timeOf(DateTime d) => hourMinute(d.hour, d.minute);

/// Translates [en] into the current language. `{name}` placeholders are
/// replaced from [args].
String tr(String en, [Map<String, Object?>? args]) {
  var s = L10n.isGerman
      ? (deStrings[en] ??
          deCalendarStrings[en] ??
          deProblemStrings[en] ??
          deAppStrings[en] ??
          en)
      : en;
  if (args != null) {
    args.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  }
  return s;
}

List<String> get monthNames => L10n.isGerman ? deMonths : _enMonths;
List<String> get dayNames => L10n.isGerman ? deDays : _enDays;

const _enMonths = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _enDays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
];

/// Short forms for tight spots. German months are abbreviated with a dot
/// ("Jan.") except the ones short enough to stand whole.
String shortMonth(int month) => L10n.isGerman
    ? deShortMonths[month - 1]
    : _enMonths[month - 1].substring(0, 3);
String shortDay(int weekday) => L10n.isGerman
    ? deShortDays[weekday - 1]
    : _enDays[weekday - 1].substring(0, 3);

/// "Mon, Mar 14, 2026" / "Mo, 14. März 2026": a whole date in little room,
/// in the same order as [monthDay].
String shortDate(DateTime d) => L10n.isGerman
    ? '${shortDay(d.weekday)}, ${d.day}. ${shortMonth(d.month)} ${d.year}'
    : '${shortDay(d.weekday)}, ${shortMonth(d.month)} ${d.day}, ${d.year}';

/// "March 14" / "14. März".
String monthDay(DateTime d) => L10n.isGerman
    ? '${d.day}. ${monthNames[d.month - 1]}'
    : '${monthNames[d.month - 1]} ${d.day}';
