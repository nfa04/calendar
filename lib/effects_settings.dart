import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:shared_preferences/shared_preferences.dart';

import 'export/export_style.dart';

/// The colour of the notebook's paper (in light mode; dark mode keeps its
/// own dark paper).
enum PaperTone {
  white('White', Color(0xFFFFFFFF)),
  cream('Cream', Color(0xFFFBF6E8)),
  sand('Sand', Color(0xFFF3EADA));

  const PaperTone(this.label, this.color);
  final String label;
  final Color color;
}

/// How a week's or month's picture is shown.
enum ThemeStyle {
  strip('Header strip'),
  watermark('Watermark');

  const ThemeStyle(this.label);
  final String label;
}

/// The look and feel of the notebook that people may want to switch off:
/// the page-turn animation, paper texture, sounds and vibration.
class EffectsSettings extends ChangeNotifier {
  EffectsSettings._();
  static final EffectsSettings instance = EffectsSettings._();

  bool _pageTurn = true, _texture = false, _slide = false;
  bool _sounds = false, _haptics = true, _writing = false;
  bool _todayOutline = false, _edges = false, _titleFade = true;
  bool _monthGrid = false;
  PaperTone _tone = PaperTone.white;
  ThemeStyle _themeStyle = ThemeStyle.strip;
  ExportStyle _exportStyle = ExportStyle.classic;
  ExportStyle _pageStyle = ExportStyle.classic;

  /// Whether paging through weeks, months and years curls the page.
  bool get pageTurn => _pageTurn;

  /// Whether pages slide sideways, following a finger or the mouse, instead
  /// of curling over. Phones always slide.
  bool get pageSlide => _slide;

  /// Grain on the paper and a shadow in the binding.
  bool get paperTexture => _texture;

  /// The stacked page edges down the sides and along the bottom that make
  /// the spread look like a book.
  bool get pageEdges => _edges;

  /// The title (the week, month or year) fading into the next one as far as
  /// the page has turned or slid.
  bool get titleFade => _titleFade;

  /// Paper rustle when turning a page.
  bool get sounds => _sounds;

  /// A pencil scratching as you write. Off unless asked for: it is a
  /// synthesised sound and not to everyone's taste.
  bool get writingSound => _writing;

  /// Whether today's day is also framed with an outline, on top of the dot.
  bool get todayOutline => _todayOutline;

  /// A light tap in the hand when a page turns.
  bool get haptics => _haptics;

  PaperTone get tone => _tone;

  /// Whether a month opens as a calendar grid instead of a list of days.
  bool get monthGrid => _monthGrid;

  /// Whether a week's or month's picture is a strip on top or a faint
  /// watermark behind the page.
  ThemeStyle get themeStyle => _themeStyle;

  /// The look last chosen for PDF exports.
  ExportStyle get exportStyle => _exportStyle;

  /// The extra look of the notebook pages on screen (light mode only);
  /// Classic is the plain notebook.
  ExportStyle get pageStyle => _pageStyle;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _pageTurn = p.getBool('effect_page_turn') ?? true;
    _slide = p.getBool('effect_page_slide') ?? false;
    _texture = p.getBool('effect_texture') ?? false;
    _edges = p.getBool('effect_page_edges') ?? false;
    _titleFade = p.getBool('effect_title_fade') ?? true;
    _sounds = p.getBool('effect_sounds') ?? false;
    _haptics = p.getBool('effect_haptics') ?? true;
    _writing = p.getBool('effect_writing_sound') ?? false;
    _todayOutline = p.getBool('effect_today_outline') ?? false;
    _monthGrid = p.getBool('month_grid') ?? false;
    _tone = PaperTone.values.firstWhere((t) => t.name == p.getString('paper_tone'),
        orElse: () => PaperTone.white);
    _themeStyle = ThemeStyle.values.firstWhere(
        (t) => t.name == p.getString('theme_style'),
        orElse: () => ThemeStyle.strip);
    _exportStyle = ExportStyle.values.firstWhere(
        (t) => t.name == p.getString('export_style'),
        orElse: () => ExportStyle.classic);
    _pageStyle = ExportStyle.values.firstWhere(
        (t) => t.name == p.getString('page_style'),
        orElse: () => ExportStyle.classic);
  }

  Future<void> _set(String key, bool v, void Function() apply) async {
    apply();
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(key, v);
  }

  Future<void> setPageTurn(bool v) => _set('effect_page_turn', v, () => _pageTurn = v);
  Future<void> setPageSlide(bool v) => _set('effect_page_slide', v, () => _slide = v);
  Future<void> setPaperTexture(bool v) => _set('effect_texture', v, () => _texture = v);
  Future<void> setPageEdges(bool v) => _set('effect_page_edges', v, () => _edges = v);
  Future<void> setTitleFade(bool v) => _set('effect_title_fade', v, () => _titleFade = v);
  Future<void> setSounds(bool v) => _set('effect_sounds', v, () => _sounds = v);
  Future<void> setWritingSound(bool v) => _set('effect_writing_sound', v, () => _writing = v);
  Future<void> setTodayOutline(bool v) => _set('effect_today_outline', v, () => _todayOutline = v);
  Future<void> setMonthGrid(bool v) => _set('month_grid', v, () => _monthGrid = v);
  Future<void> setHaptics(bool v) => _set('effect_haptics', v, () => _haptics = v);

  Future<void> setTone(PaperTone t) async {
    _tone = t;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString('paper_tone', t.name);
  }

  Future<void> setThemeStyle(ThemeStyle t) async {
    _themeStyle = t;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString('theme_style', t.name);
  }

  Future<void> setExportStyle(ExportStyle t) async {
    _exportStyle = t;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString('export_style', t.name);
  }

  Future<void> setPageStyle(ExportStyle t) async {
    _pageStyle = t;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString('page_style', t.name);
  }
}
