import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A font the user imported from a .ttf/.otf file.
class ImportedFont {
  const ImportedFont({required this.family, required this.label, required this.file});

  /// Unique family name registered with Flutter.
  final String family;

  /// Human-readable name shown in settings.
  final String label;

  /// File name inside the app's fonts directory.
  final String file;

  Map<String, String> toJson() => {'family': family, 'label': label, 'file': file};

  static ImportedFont fromJson(Map<String, dynamic> j) => ImportedFont(
      family: j['family'] as String,
      label: j['label'] as String,
      file: j['file'] as String);
}

/// The font used across the app: a built-in choice or an imported file.
/// Imported files are copied into the app's own storage so they survive the
/// original being moved or deleted.
class FontSettings extends ChangeNotifier {
  FontSettings._();
  static final FontSettings instance = FontSettings._();

  static const _selectedKey = 'font_family';
  static const _importedKey = 'imported_fonts';

  /// Built-in choices; a null family is the platform default.
  static const builtIns = <(String, String?)>[
    ('Default', null),
    ('Serif', 'serif'),
    ('Monospace', 'monospace'),
  ];

  String? _selected;
  List<ImportedFont> _imported = const [];

  String? get selectedFamily => _selected;

  /// The family to give the theme: the built-in names mean something only on
  /// some systems, so "Serif" is the bundled Noto Serif and "Monospace" is
  /// Courier where the system has no font of that name (iOS, macOS).
  String? get themeFamily => switch (_selected) {
        'serif' => 'NotoSerif',
        'monospace' => switch (defaultTargetPlatform) {
            TargetPlatform.iOS || TargetPlatform.macOS => 'Courier',
            _ => 'monospace',
          },
        final f => f,
      };
  List<ImportedFont> get imported => _imported;

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/fonts').create(recursive: true);
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _selected = prefs.getString(_selectedKey);
    final fonts = <ImportedFont>[];
    for (final raw in prefs.getStringList(_importedKey) ?? const <String>[]) {
      try {
        final f = ImportedFont.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        await _register(f);
        fonts.add(f);
      } catch (_) {
        // File missing or corrupt: drop it quietly.
      }
    }
    _imported = fonts;
    if (_selected != null &&
        !builtIns.any((b) => b.$2 == _selected) &&
        !fonts.any((f) => f.family == _selected)) {
      _selected = null;
    }
    notifyListeners();
  }

  Future<void> _register(ImportedFont f) async {
    final dir = await _dir();
    final bytes = await File('${dir.path}/${f.file}').readAsBytes();
    final loader = FontLoader(f.family)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
  }

  Future<void> select(String? family) async {
    _selected = family;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (family == null) {
      await prefs.remove(_selectedKey);
    } else {
      await prefs.setString(_selectedKey, family);
    }
  }

  /// Copies [source] into app storage and selects it. Throws if the file
  /// is not a usable font.
  Future<void> import(String sourcePath) async {
    final name = sourcePath.split(RegExp(r'[\\/]')).last;
    final label = name.replaceFirst(RegExp(r'\.(ttf|otf)$', caseSensitive: false), '');
    final id = DateTime.now().microsecondsSinceEpoch;
    final font = ImportedFont(
        family: 'imported_$id', label: label, file: '$id${_ext(name)}');
    final dir = await _dir();
    final dest = await File(sourcePath).copy('${dir.path}/${font.file}');
    try {
      await _register(font);
    } catch (_) {
      await dest.delete();
      rethrow;
    }
    _imported = [..._imported, font];
    await _saveImported();
    await select(font.family);
  }

  Future<void> remove(ImportedFont font) async {
    _imported = [for (final f in _imported) if (f != font) f];
    final wasSelected = _selected == font.family;
    try {
      await File('${(await _dir()).path}/${font.file}').delete();
    } catch (_) {}
    await _saveImported();
    if (wasSelected) {
      await select(null);
    } else {
      notifyListeners();
    }
  }

  Future<void> _saveImported() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _importedKey, [for (final f in _imported) jsonEncode(f.toJson())]);
  }

  static String _ext(String name) =>
      name.toLowerCase().endsWith('.otf') ? '.otf' : '.ttf';
}
