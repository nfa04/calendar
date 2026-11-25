import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'effects_settings.dart';
import 'export/export_style.dart';

/// Light, dark, or follow the system.
class ThemeSettings extends ChangeNotifier {
  ThemeSettings._();
  static final ThemeSettings instance = ThemeSettings._();

  static const _key = 'theme_mode';

  ThemeMode _mode = ThemeMode.system;
  ThemeMode get mode => _mode;

  Future<void> load() async {
    final name = (await SharedPreferences.getInstance()).getString(_key);
    _mode = ThemeMode.values.firstWhere((m) => m.name == name,
        orElse: () => ThemeMode.system);
  }

  Future<void> select(ThemeMode mode) async {
    _mode = mode;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString(_key, mode.name);
  }
}

/// The notebook's colours for the brightness currently being shown.
/// [dark] is set by the app each time the theme resolves.
class Palette {
  static bool dark = false;

  static Color get desk => dark ? const Color(0xFF121214) : Colors.white;
  /// The look picked under "More styles", or null for the plain notebook.
  /// Dark mode keeps its own colours but takes the look's shapes (dotted
  /// rules, header bands, tape, sprig).
  static ExportLook? get look {
    final st = EffectsSettings.instance.pageStyle;
    return st == ExportStyle.classic ? null : st.look;
  }

  static ExportLook? get _lightLook => dark ? null : look;

  static Color get paper =>
      dark ? const Color(0xFF1B1B1E) : _lightLook?.paper ?? EffectsSettings.instance.tone.color;
  static Color get ink => dark ? const Color(0xFFECECEE) : _lightLook?.ink ?? const Color(0xFF1C1C1E);
  static Color get muted => dark ? const Color(0xFF8E8E93) : _lightLook?.muted ?? const Color(0xFF9A9A9F);
  static Color get rule => dark ? const Color(0xFF38383C) : _lightLook?.rule ?? const Color(0xFFE6E6E8);
  static Color get selected => dark ? const Color(0xFF2A2A2E) : const Color(0xFFF3F3F4);

  /// A pastel day colour, toned down on dark paper so text stays readable.
  static Color day(Color c) =>
      dark ? Color.lerp(c, const Color(0xFF1B1B1E), 0.68)! : c;
}
