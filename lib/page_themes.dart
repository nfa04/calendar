import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'effects_settings.dart';
import 'l10n.dart';
import 'problems.dart';
import 'photos.dart';
import 'storage/planner_store.dart';
import 'sync/sync_engine.dart';

/// A picture chosen for a week or a month, ready to show.
class PageArt {
  const PageArt(this.photoId, this.aspect, this.style);
  final String photoId;
  final double aspect;
  final ThemeStyle style;
}

/// The key a week's picture is stored under (`week-2026-11-16`).
String weekScope(DateTime monday) => 'week-${_day(monday)}';

/// The key a month's picture is stored under (`month-2026-11`).
String monthScope(int year, int month) =>
    'month-$year-${month.toString().padLeft(2, '0')}';

/// The key a year's picture is stored under (`year-2026`).
String yearScope(int year) => 'year-$year';

/// The key the notes pages' picture is stored under.
const notesScope = 'notes';

/// The month a week counts as part of: the one its Thursday falls in.
String monthScopeOfWeek(DateTime monday) {
  final thu = DateTime(monday.year, monday.month, monday.day + 3);
  return monthScope(thu.year, thu.month);
}

String _day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Height of the header strip on a book [bookHeight] pixels tall. The PDF
/// export uses the same figure, so pages come out as they look.
double themeStripHeight(double bookHeight) => (bookHeight * 0.16).clamp(60.0, 120.0);

/// Margin around the picture inside the strip.
const themeStripInset = 10.0;

/// A week's or month's picture, synchronised as the items `theme/<scope>`.
/// The picture itself is stored by [PhotoBook] (under [themeSection]).
class ThemeBook extends ChangeNotifier {
  ThemeBook._();
  static final ThemeBook instance = ThemeBook._();

  PlannerStore? _store;
  final _themes = <String, String>{}; // scope -> photo id

  bool _hooked = false;
  bool _waiting = false;

  /// A picture can arrive from another device after the entry that names it;
  /// show it as soon as it does.
  void _photosChanged() {
    final missing = _themes.values.any((id) => PhotoBook.instance[id] == null);
    if (_waiting && !missing) notifyListeners();
    _waiting = missing;
  }

  Future<void> attach(PlannerStore store) async {
    if (!_hooked) {
      _hooked = true;
      PhotoBook.instance.addListener(_photosChanged);
    }
    _store = store;
    _themes.clear();
    var unreadable = 0;
    (await store.loadThemes()).forEach((scope, json) {
      final id = _idOf(json);
      if (id != null) {
        _themes[scope] = id;
      } else {
        unreadable++; // kept in the database
      }
    });
    const problem = 'themes-unreadable';
    if (unreadable == 0) {
      ProblemCenter.instance.clear(problem);
    } else {
      ProblemCenter.instance.report(Problem(
        id: problem,
        source: 'notes',
        message: unreadable == 1
            ? tr('1 page picture could not be read.')
            : tr('{n} page pictures could not be read.', {'n': unreadable}),
      ));
    }
  }

  static String _json(String photoId) => jsonEncode({'p': photoId});
  static String? _idOf(String json) {
    try {
      return (jsonDecode(json) as Map<String, dynamic>)['p'] as String?;
    } catch (_) {
      return null;
    }
  }

  bool has(String scope) => _themes.containsKey(scope);

  /// The first of [scopes] (most specific first) that has a picture.
  PageArt? resolve(List<String> scopes) {
    for (final s in scopes) {
      final id = _themes[s];
      final placement = id == null ? null : PhotoBook.instance[id];
      if (placement != null) {
        return PageArt(id!, placement.aspect, EffectsSettings.instance.themeStyle);
      }
    }
    return null;
  }

  /// Gives [scope] a new picture (already shrunk, see [shrink]).
  Future<void> set(String scope, Uint8List jpeg, double aspect) async {
    final old = _themes[scope];
    final id = await PhotoBook.instance.addTheme(jpeg, aspect);
    _themes[scope] = id;
    await _store?.saveTheme(scope, _json(id));
    SyncEngine.instance.touch('theme/$scope');
    if (old != null) await PhotoBook.instance.remove(old);
    notifyListeners();
  }

  Future<void> clear(String scope) async {
    final old = _themes.remove(scope);
    if (old == null) return;
    await _store?.saveTheme(scope, null);
    SyncEngine.instance.touch('theme/$scope');
    await PhotoBook.instance.remove(old);
    notifyListeners();
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get keys => _themes.keys;
  String? json(String scope) {
    final id = _themes[scope];
    return id == null ? null : _json(id);
  }

  Future<void> applyRemote(String scope, Uint8List? bytes) async {
    final id = bytes == null ? null : _idOf(utf8.decode(bytes));
    if (id == null) {
      _themes.remove(scope);
      await _store?.saveTheme(scope, null);
    } else {
      _themes[scope] = id;
      await _store?.saveTheme(scope, _json(id));
    }
    notifyListeners();
  }
}

/// Tells the book frames below which picture, if any, the open week or month
/// wears.
class PageThemeScope extends InheritedWidget {
  const PageThemeScope({super.key, required this.art, required super.child});

  final PageArt? art;

  static PageArt? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PageThemeScope>()?.art;

  @override
  bool updateShouldNotify(PageThemeScope old) =>
      old.art?.photoId != art?.photoId || old.art?.style != art?.style;
}

/// A theme picture, cropped to fill its box. Empty until it has loaded.
class ThemePicture extends StatelessWidget {
  const ThemePicture({super.key, required this.art, this.opacity = 1});

  final PageArt art;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PhotoBook.instance,
      builder: (context, _) {
        final book = PhotoBook.instance;
        final bytes = book.failed(art.photoId) ? null : book.picture(art.photoId);
        if (bytes == null) {
          if (!book.failed(art.photoId)) return const SizedBox.shrink();
          return Center(
            child: IconButton(
                onPressed: () => book.retry(art.photoId),
                icon: const Icon(Icons.refresh)),
          );
        }
        return Image.memory(
          bytes,
          errorBuilder: (_, _, _) => Center(
            child: IconButton(
                onPressed: () => book.retry(art.photoId),
                icon: const Icon(Icons.refresh)),
          ),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          opacity: AlwaysStoppedAnimation(opacity),
        );
      },
    );
  }
}
