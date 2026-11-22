import 'package:flutter/widgets.dart';

import 'l10n_de.dart';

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
}

/// Translates [en] into the current language. `{name}` placeholders are
/// replaced from [args].
String tr(String en, [Map<String, Object?>? args]) {
  var s = L10n.isGerman ? (deStrings[en] ?? en) : en;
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

/// "March 14" / "14. März".
String monthDay(DateTime d) => L10n.isGerman
    ? '${d.day}. ${monthNames[d.month - 1]}'
    : '${monthNames[d.month - 1]} ${d.day}';
