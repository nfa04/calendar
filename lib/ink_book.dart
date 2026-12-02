import 'dart:async';
import 'dart:convert' show base64;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:pen_ink/pen_ink.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'storage/planner_store.dart';
import 'sync/save_guard.dart';
import 'sync/sync_engine.dart';
import 'theme_settings.dart';

/// Pen colours; a stroke stores the index, so ink follows light/dark mode.
abstract final class InkPalette {
  static const count = 4;
  static const names = ['Ink', 'Red', 'Blue', 'Green'];

  /// Custom colours are stored as opaque ARGB, which can never be a palette
  /// index.
  static const customBase = 0x01000000;
  static bool isCustom(int i) => i >= customBase;
  static int fromColor(Color c) => 0xFF000000 | (c.toARGB32() & 0xFFFFFF);

  static Color resolve(int i) => resolveFor(i, dark: Palette.dark);

  /// The colour on dark or light paper (a printout is always light).
  static Color resolveFor(int i, {required bool dark}) {
    if (isCustom(i)) return Color(i);
    return switch (i) {
      1 => dark ? const Color(0xFFFF7B6E) : const Color(0xFFC0392B),
      2 => dark ? const Color(0xFF86B6FF) : const Color(0xFF2D5BA8),
      3 => dark ? const Color(0xFF74D3A0) : const Color(0xFF2E7D4F),
      _ => dark ? const Color(0xFFECECEE) : const Color(0xFF1C1C1E),
    };
  }
}

/// The handwriting toolbar's state, remembered between launches.
class InkSettings extends ChangeNotifier {
  InkSettings._();
  static final InkSettings instance = InkSettings._();

  bool _visible = true, _penOn = false, _erasing = false;

  /// "Draw with finger" as set in settings; null until it is set.
  bool? _finger;

  /// Whether a pen has ever touched the screen here. Until one has (a phone,
  /// say), fingers are all there is to write with, so they draw.
  bool _stylusSeen = false;

  /// Whether [_watchForPen] is listening.
  bool _watching = false;
  bool _lassoing = false;
  int _color = 0;
  InkTool _tool = InkTool.pen;

  /// Whether the ink layer is shown at all.
  bool get visible => _visible;

  /// Whether the pen is armed (it draws instead of typing).
  bool get penOn => _penOn;
  bool get erasing => _erasing;

  /// Whether the pen selects and moves ink instead of drawing.
  bool get lassoing => _lassoing;
  InkTool get tool => _tool;

  /// The line width of the current tool, in logical pixels.
  double get width => widthOf(_tool);

  static double widthOf(InkTool t) => switch (t) {
        InkTool.pen => 1.8,
        InkTool.pencil => 1.6,
        InkTool.fountain => 2.0,
        InkTool.marker => 3.6,
        InkTool.highlighter => 12,
      };

  static String nameOf(InkTool t) => switch (t) {
        InkTool.pen => 'Pen',
        InkTool.pencil => 'Pencil',
        InkTool.fountain => 'Fountain pen',
        InkTool.marker => 'Marker',
        InkTool.highlighter => 'Highlighter',
      };
  bool get fingerDraws => _finger ?? !_stylusSeen;
  int get color => _color;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _visible = p.getBool('ink_visible') ?? true;
    _finger = p.getBool('ink_finger');
    _stylusSeen = p.getBool('ink_stylus_seen') ?? false;
    // Loaded again (the tests do): it is already watching.
    if (!_stylusSeen && !_watching) {
      _watching = true;
      GestureBinding.instance.pointerRouter.addGlobalRoute(_watchForPen);
    }
    _color = (p.getInt('ink_color') ?? 0);
    if (!InkPalette.isCustom(_color)) _color = _color.clamp(0, InkPalette.count - 1);
    final t = p.getInt('ink_tool') ?? 0;
    _tool = InkTool.values[t.clamp(0, InkTool.values.length - 1)];
  }

  void _watchForPen(PointerEvent e) {
    if (e is! PointerDownEvent ||
        (e.kind != PointerDeviceKind.stylus &&
            e.kind != PointerDeviceKind.invertedStylus)) {
      return;
    }
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_watchForPen);
    _watching = false;
    _stylusSeen = true;
    notifyListeners();
    _save();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('ink_visible', _visible);
    final f = _finger;
    if (f != null) await p.setBool('ink_finger', f);
    await p.setBool('ink_stylus_seen', _stylusSeen);
    await p.setInt('ink_color', _color);
    await p.setInt('ink_tool', _tool.index);
  }

  void togglePen() {
    _penOn = !_penOn;
    if (_penOn) _visible = true;
    _erasing = false;
    _lassoing = false;
    notifyListeners();
    _save();
  }

  void setVisible(bool v) {
    _visible = v;
    if (!v) _penOn = false;
    notifyListeners();
    _save();
  }

  void setErasing(bool v) {
    _erasing = v;
    if (v) _lassoing = false;
    notifyListeners();
  }

  void setLassoing(bool v) {
    _lassoing = v;
    if (v) _erasing = false;
    notifyListeners();
  }

  void setColor(int c) {
    _color = c;
    _erasing = false;
    _lassoing = false;
    notifyListeners();
    _save();
  }

  void setTool(InkTool t) {
    _tool = t;
    _erasing = false;
    _lassoing = false;
    notifyListeners();
    _save();
  }

  void setFingerDraws(bool v) {
    _finger = v;
    notifyListeners();
    _save();
  }
}

/// All handwriting, by section key (e.g. "2026-11-21"), kept in memory and
/// written through to SQLite shortly after each change.
class InkBook {
  InkBook._();
  static final InkBook instance = InkBook._();

  PlannerStore? _store;
  final _data = <String, List<InkStroke>>{};
  final _rev = <String, ValueNotifier<int>>{};
  final _timers = <String, Timer>{};
  final _undo = <_Op>[];
  final undoDepth = ValueNotifier<int>(0);

  Future<void> attach(PlannerStore store) async {
    _store = store;
    final raw = await store.loadInk();
    raw.forEach((k, v) => _data[k] = InkCodec.decode(v));
  }

  List<InkStroke> strokesOf(String key) => _data[key] ?? const [];

  /// Changes whenever the strokes of [key] do.
  ValueListenable<int> revisionOf(String key) =>
      _rev.putIfAbsent(key, () => ValueNotifier(0));

  void add(String key, InkStroke s, {bool record = true}) {
    _data[key] = [...strokesOf(key), s];
    if (record) _push(_Op(key, added: [s]));
    _changed(key);
  }

  void erase(String key, List<InkStroke> hit) {
    final old = strokesOf(key);
    final gone = {
      for (var i = 0; i < old.length; i++)
        if (hit.contains(old[i])) i: old[i],
    };
    _data[key] = [
      for (var i = 0; i < old.length; i++)
        if (!gone.containsKey(i)) old[i],
    ];
    _push(_Op(key, removed: gone));
    _changed(key);
  }

  /// Swaps [old] strokes for [changed] ones (moved, say) in place, as one
  /// undoable step.
  void replace(String key, List<InkStroke> old, List<InkStroke> changed) {
    final list = [...strokesOf(key)];
    final removed = <int, InkStroke>{};
    for (var k = 0; k < old.length; k++) {
      final i = list.indexOf(old[k]);
      if (i < 0) continue;
      removed[i] = old[k];
      list[i] = changed[k];
    }
    if (removed.isEmpty) return;
    _data[key] = list;
    _push(_Op(key, added: changed, removed: removed));
    _changed(key);
  }

  bool get canUndo => _undo.isNotEmpty;

  /// Reverts the latest stroke or erasure, wherever it was made.
  void undo() {
    if (_undo.isEmpty) return;
    final op = _undo.removeLast();
    undoDepth.value = _undo.length;
    var list = [...strokesOf(op.key)];
    list.removeWhere(op.added.contains);
    final idx = op.removed.keys.toList()..sort();
    for (final i in idx) {
      list.insert(i.clamp(0, list.length), op.removed[i]!);
    }
    _data[op.key] = list;
    _changed(op.key);
  }

  void _push(_Op op) {
    _undo.add(op);
    if (_undo.length > 100) _undo.removeAt(0);
    undoDepth.value = _undo.length;
  }

  void _changed(String key) {
    (_rev[key] ??= ValueNotifier(0)).value++;
    _timers[key]?.cancel();
    _timers[key] = Timer(const Duration(milliseconds: 600), () => _save(key));
  }

  Future<void> _save(String key) async {
    _timers.remove(key)?.cancel();
    SyncEngine.instance.touch('ink/$key');
    final store = _store;
    if (store == null) return;
    // Failure keeps the strokes in memory and retries (and shows a problem).
    await SaveGuard.instance.run('ink/$key', () {
      final list = strokesOf(key);
      return store.saveInk(key, list.isEmpty ? null : InkCodec.encode(list));
    });
  }

  /// Wipes a section's handwriting (its page was removed).
  void clear(String key) {
    if (strokesOf(key).isEmpty) return;
    _data.remove(key);
    _changed(key);
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get keys =>
      [for (final e in _data.entries) if (e.value.isNotEmpty) e.key];

  Uint8List? encoded(String key) {
    final list = strokesOf(key);
    return list.isEmpty ? null : InkCodec.encode(list);
  }

  /// Takes over what another device wrote.
  Future<void> applyRemote(String key, Uint8List? data) async {
    // Strokes drawn a moment ago and not saved yet are kept, joined with the
    // other device's.
    final drawing = _timers.remove(key);
    drawing?.cancel();
    var list = data == null ? <InkStroke>[] : InkCodec.decode(data);
    if (drawing != null) list = joinStrokes(strokesOf(key), list);
    if (list.isEmpty) {
      _data.remove(key);
    } else {
      _data[key] = list;
    }
    (_rev[key] ??= ValueNotifier(0)).value++;
    if (drawing != null) SyncEngine.instance.touch('ink/$key');
    final store = _store;
    if (store == null) return;
    await SaveGuard.instance.run('ink/$key', () {
      final l = strokesOf(key);
      return store.saveInk(key, l.isEmpty ? null : InkCodec.encode(l));
    });
  }

  /// [mine] followed by those strokes of [theirs] that [mine] lacks.
  static List<InkStroke> joinStrokes(List<InkStroke> mine, List<InkStroke> theirs) {
    final have = {for (final s in mine) _id(s)};
    return [
      ...mine,
      for (final s in theirs)
        if (have.add(_id(s))) s,
    ];
  }

  static String _id(InkStroke s) => base64.encode(InkCodec.encode([s]));

  /// Writes pending changes now (e.g. when the app goes to the background).
  Future<void> flush() async {
    for (final k in _timers.keys.toList()) {
      await _save(k);
    }
  }
}

class _Op {
  _Op(this.key, {this.added = const [], this.removed = const {}});
  final String key;
  final List<InkStroke> added;
  final Map<int, InkStroke> removed;
}
