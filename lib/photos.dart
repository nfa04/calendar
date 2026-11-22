import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as im;

import 'l10n.dart';
import 'storage/planner_store.dart';
import 'sync/sync_engine.dart';
import 'theme_settings.dart';

/// Where a photo sits on a page. Positions are fractions of the section, so
/// the photo lands in the same place on a phone and on a tablet.
class PhotoPlacement {
  const PhotoPlacement({
    required this.id,
    required this.section,
    required this.x,
    required this.y,
    required this.width,
    required this.rotation,
    required this.aspect,
  });

  final String id;

  /// The page or day it is stuck on (an ink/note key such as `2026-11-21`).
  final String section;

  /// Centre, as a fraction of the section's width and height.
  final double x, y;

  /// Width as a fraction of the section's width.
  final double width;

  /// Radians.
  final double rotation;

  /// Width divided by height of the picture.
  final double aspect;

  PhotoPlacement copyWith({double? x, double? y, double? width, double? rotation}) =>
      PhotoPlacement(
        id: id,
        section: section,
        x: x ?? this.x,
        y: y ?? this.y,
        width: width ?? this.width,
        rotation: rotation ?? this.rotation,
        aspect: aspect,
      );

  String toJson() => jsonEncode(
      {'s': section, 'x': x, 'y': y, 'w': width, 'r': rotation, 'a': aspect});

  static PhotoPlacement? fromJson(String id, String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return PhotoPlacement(
        id: id,
        section: m['s'] as String,
        x: (m['x'] as num).toDouble(),
        y: (m['y'] as num).toDouble(),
        width: (m['w'] as num).toDouble(),
        rotation: (m['r'] as num).toDouble(),
        aspect: (m['a'] as num).toDouble(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Photos stuck on pages. Placements are kept in memory, the pictures in the
/// database (loaded when first shown), and both go through the sync as the
/// items `pmeta/<id>` and `photo/<id>`.
/// The pseudo-section that holds theme pictures; no page shows it.
const themeSection = 'theme';

class PhotoBook extends ChangeNotifier {
  PhotoBook._();
  static final PhotoBook instance = PhotoBook._();

  static const maxEdge = 1400;
  static const _cacheLimit = 60;

  PlannerStore? _store;
  final _placements = <String, PhotoPlacement>{};
  final _pictures = <String, Uint8List>{};
  final _loading = <String>{};

  Future<void> attach(PlannerStore store) async {
    _store = store;
    _placements.clear();
    (await store.loadPhotoMeta()).forEach((id, json) {
      final p = PhotoPlacement.fromJson(id, json);
      if (p != null) _placements[id] = p;
    });
  }

  List<PhotoPlacement> on(String section) =>
      [for (final p in _placements.values) if (p.section == section) p];

  PhotoPlacement? operator [](String id) => _placements[id];

  Iterable<PhotoPlacement> get all => _placements.values;

  /// The photo whose handles are showing, if any.
  String? selected;

  void select(String? id) {
    selected = id;
    notifyListeners();
  }

  /// The picture if it is already in memory; otherwise starts loading it and
  /// notifies when it arrives.
  Uint8List? picture(String id) {
    final have = _pictures[id];
    if (have != null) return have;
    if (_loading.add(id)) {
      _store?.loadPhotoData(id).then((data) {
        _loading.remove(id);
        if (data != null) {
          _remember(id, data);
          notifyListeners();
        }
      });
    }
    return null;
  }

  void _remember(String id, Uint8List data) {
    _pictures.remove(id);
    _pictures[id] = data;
    while (_pictures.length > _cacheLimit) {
      _pictures.remove(_pictures.keys.first);
    }
  }

  /// Sticks a new picture (already shrunk, see [shrink]) onto [section].
  Future<void> add(String section, Uint8List jpeg, double aspect) async {
    final rnd = math.Random();
    final id = List.generate(8, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final p = PhotoPlacement(
      id: id,
      section: section,
      x: 0.7 + rnd.nextDouble() * 0.1,
      y: 0.55 + rnd.nextDouble() * 0.1,
      width: 0.34,
      rotation: (rnd.nextDouble() - 0.5) * 0.14,
      aspect: aspect,
    );
    _placements[id] = p;
    _remember(id, jpeg);
    await _store?.savePhotoData(id, jpeg);
    await _store?.savePhotoMeta(id, p.toJson());
    SyncEngine.instance.touch('photo/$id');
    SyncEngine.instance.touch('pmeta/$id');
    notifyListeners();
  }

  /// Stores a picture used as a week's or month's theme. It is a photo that
  /// belongs to no page, so it syncs like the others but is never stuck on one.
  Future<String> addTheme(Uint8List jpeg, double aspect) async {
    final rnd = math.Random();
    final id = List.generate(8, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final p = PhotoPlacement(
        id: id, section: themeSection, x: 0.5, y: 0.5, width: 1, rotation: 0, aspect: aspect);
    _placements[id] = p;
    _remember(id, jpeg);
    await _store?.savePhotoData(id, jpeg);
    await _store?.savePhotoMeta(id, p.toJson());
    SyncEngine.instance.touch('photo/$id');
    SyncEngine.instance.touch('pmeta/$id');
    notifyListeners();
    return id;
  }

  /// Moves/resizes/turns a photo while a finger is on it; nothing is written
  /// until [commit].
  void adjust(String id, PhotoPlacement Function(PhotoPlacement) change) {
    final p = _placements[id];
    if (p == null) return;
    _placements[id] = change(p);
    notifyListeners();
  }

  Future<void> commit(String id) async {
    final p = _placements[id];
    if (p == null) return;
    await _store?.savePhotoMeta(id, p.toJson());
    SyncEngine.instance.touch('pmeta/$id');
  }

  Future<void> remove(String id) async {
    if (selected == id) selected = null;
    _placements.remove(id);
    _pictures.remove(id);
    await _store?.savePhotoMeta(id, null); // also drops the picture
    SyncEngine.instance.touch('pmeta/$id');
    SyncEngine.instance.touch('photo/$id');
    notifyListeners();
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get metaKeys => _placements.keys;
  Future<List<String>> pictureKeys() async => await _store?.photoDataIds() ?? [];
  String? metaJson(String id) => _placements[id]?.toJson();
  Future<Uint8List?> pictureBytes(String id) async =>
      _pictures[id] ?? await _store?.loadPhotoData(id);

  Future<void> applyMeta(String id, Uint8List? bytes) async {
    final p = bytes == null ? null : PhotoPlacement.fromJson(id, utf8.decode(bytes));
    if (p == null) {
      _placements.remove(id);
      _pictures.remove(id);
      await _store?.savePhotoMeta(id, null);
    } else {
      _placements[id] = p;
      await _store?.savePhotoMeta(id, p.toJson());
    }
    notifyListeners();
  }

  Future<void> applyPicture(String id, Uint8List? bytes) async {
    if (bytes == null) {
      _pictures.remove(id);
      await _store?.savePhotoData(id, null);
    } else {
      _remember(id, bytes);
      await _store?.savePhotoData(id, bytes);
    }
    notifyListeners();
  }
}

/// Scales a picked photo down and re-encodes it as JPEG, so it is small
/// enough for a calendar server. Returns the JPEG and width/height, or null
/// if it isn't an image we can read.
(Uint8List, double)? shrink(Uint8List raw) {
  var img = im.decodeImage(raw);
  if (img == null) return null;
  img = im.bakeOrientation(img);
  final longest = math.max(img.width, img.height);
  if (longest > PhotoBook.maxEdge) {
    img = img.width >= img.height
        ? im.copyResize(img, width: PhotoBook.maxEdge)
        : im.copyResize(img, height: PhotoBook.maxEdge);
  }
  return (Uint8List.fromList(im.encodeJpg(img, quality: 80)), img.width / img.height);
}

/// Lets the user choose a picture and returns it shrunk (JPEG and aspect),
/// or null if none was chosen. Shows a message if it can't be read.
Future<(Uint8List, double)?> pickPicture(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final picked = await FilePicker.pickFiles(
      type: FileType.image,
      // iPhones and iPads shoot HEIC; ask for JPEG, which every part of the
      // app (and a PDF) can use.
      darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.compatible),
    );
    if (picked.isEmpty) return null;
    final raw = await picked.first.readAsBytes();
    final small = await compute(shrink, raw);
    if (small == null) throw 'not an image';
    return small;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(tr("Couldn't use that picture."))));
    return null;
  }
}

/// Lets the user choose a picture and sticks it on [section].
Future<void> addPhotoTo(BuildContext context, String section) async {
  final small = await pickPicture(context);
  if (small != null) await PhotoBook.instance.add(section, small.$1, small.$2);
}

/// The photos stuck on one page or day, above its text and below its ink.
class SectionPhotos extends StatefulWidget {
  const SectionPhotos({super.key, required this.section});

  final String section;

  @override
  State<SectionPhotos> createState() => _SectionPhotosState();
}

class _SectionPhotosState extends State<SectionPhotos> {
  // Lets a photo's handle turn a finger position into one on this page.
  final _area = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PhotoBook.instance,
      builder: (context, _) {
        final photos = PhotoBook.instance.on(widget.section);
        if (photos.isEmpty) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, box) => Stack(
            key: _area,
            clipBehavior: Clip.none,
            children: [
              for (final p in photos)
                _PhotoTile(
                    key: ValueKey(p.id),
                    placement: p,
                    area: box.biggest,
                    areaKey: _area),
            ],
          ),
        );
      },
    );
  }
}

/// The white edge around a printed photo, in logical pixels.
const photoBorder = 5.0;

class _PhotoTile extends StatefulWidget {
  const _PhotoTile(
      {super.key, required this.placement, required this.area, required this.areaKey});

  final PhotoPlacement placement;
  final Size area;
  final GlobalKey areaKey;

  @override
  State<_PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<_PhotoTile> {
  // Pinch (two fingers) start values.
  double _startWidth = 0, _startRotation = 0;
  // Handle drag: where the finger was relative to the photo's centre.
  Offset _handleFrom = Offset.zero;

  static const _selectColor = Color(0xFF3B82F6);

  Offset? _pointer(Offset global) {
    final box = widget.areaKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(global);
  }

  Offset get _centre => Offset(
      widget.placement.x * widget.area.width, widget.placement.y * widget.area.height);

  @override
  Widget build(BuildContext context) {
    final p = widget.placement, area = widget.area;
    final book = PhotoBook.instance;
    final w = (p.width * area.width).clamp(28.0, 4000.0);
    final h = (w - 2 * photoBorder) / p.aspect + 2 * photoBorder;
    final bytes = book.picture(p.id);
    final selected = book.selected == p.id;
    return Positioned(
      left: p.x * area.width - w / 2,
      top: p.y * area.height - h / 2,
      width: w,
      height: h,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => book.select(selected ? null : p.id),
        onScaleStart: (_) {
          _startWidth = p.width;
          _startRotation = p.rotation;
        },
        onScaleUpdate: (d) => book.adjust(
            p.id,
            (c) => c.copyWith(
                  x: (c.x + d.focalPointDelta.dx / area.width).clamp(0.0, 1.0),
                  y: (c.y + d.focalPointDelta.dy / area.height).clamp(0.0, 1.0),
                  width: (_startWidth * d.scale).clamp(_minWidth, 0.9),
                  rotation: _startRotation + d.rotation,
                )),
        onScaleEnd: (_) => book.commit(p.id),
        child: Transform.rotate(
          angle: p.rotation,
          child: Stack(clipBehavior: Clip.none, children: [
            // The print, glued flat: a thin tight shadow.
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFFFDFCF8),
                  boxShadow: [
                    BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 2,
                        offset: const Offset(0.5, 1)),
                    BoxShadow(
                        color: Colors.black.withValues(alpha: 0.1),
                        blurRadius: 6,
                        offset: const Offset(1, 2)),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(photoBorder),
                  child: Stack(fit: StackFit.expand, children: [
                    bytes == null
                        ? ColoredBox(color: Palette.rule)
                        : Image.memory(bytes,
                            fit: BoxFit.cover,
                            cacheWidth: (w * 2).round(),
                            gaplessPlayback: true),
                    // The sheen of glossy paper.
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          stops: [0, 0.45, 1],
                          colors: [
                            Color(0x33FFFFFF),
                            Color(0x00FFFFFF),
                            Color(0x1A000000),
                          ],
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
            if (selected) ..._controls(context, w),
          ]),
        ),
      ),
    );
  }

  /// Smallest width, as a fraction of the page. The controls shrink to fit.
  static const _minWidth = 0.08;

  List<Widget> _controls(BuildContext context, double w) {
    final bs = (w / 5).clamp(18.0, 26.0);
    final hs = (w / 3.5).clamp(20.0, 32.0);
    final p = widget.placement;
    Widget button(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tip,
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              width: bs,
              height: bs,
              margin: const EdgeInsets.only(right: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(bs / 2),
                boxShadow: const [BoxShadow(color: Color(0x44000000), blurRadius: 3)],
              ),
              child: Icon(icon, size: bs * 0.6, color: const Color(0xFF1C1C1E)),
            ),
          ),
        );
    return [
      // The outline of what is selected.
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
                border: Border.all(color: _selectColor, width: 1.5)),
          ),
        ),
      ),
      Positioned(
        left: 5,
        top: 5,
        child: Row(children: [
          button(Icons.fullscreen, tr('View'), () => _open(context)),
          button(Icons.delete_outline, tr('Remove'), () => _confirmRemove(context)),
          button(Icons.check, tr('Done'), () => PhotoBook.instance.select(null)),
        ]),
      ),
      // Drag the corner to make the photo bigger or smaller and turn it.
      Positioned(
        right: 4,
        bottom: 4,
        child: Tooltip(
          message: tr('Drag to resize'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) {
              final at = _pointer(d.globalPosition);
              if (at == null) return;
              _handleFrom = at - _centre;
              _startWidth = p.width;
              _startRotation = p.rotation;
            },
            onPanUpdate: (d) {
              final at = _pointer(d.globalPosition);
              if (at == null || _handleFrom.distance < 1) return;
              final v = at - _centre;
              // How much further from (or nearer to) the middle than where
              // the finger started, and how far round it has swung.
              final scale = v.distance / _handleFrom.distance;
              final turn = math.atan2(v.dy, v.dx) - math.atan2(_handleFrom.dy, _handleFrom.dx);
              PhotoBook.instance.adjust(
                  p.id,
                  (c) => c.copyWith(
                      width: (_startWidth * scale).clamp(_minWidth, 0.9),
                      rotation: _startRotation + turn));
            },
            onPanEnd: (_) => PhotoBook.instance.commit(p.id),
            child: Container(
              width: hs,
              height: hs,
              decoration: BoxDecoration(
                color: _selectColor,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 3)],
              ),
              child: Icon(Icons.open_in_full, size: hs * 0.47, color: Colors.white),
            ),
          ),
        ),
      ),
    ];
  }

  Future<void> _confirmRemove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove this photo?')),
        content: Text(tr('It is removed from every synced device too.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Keep'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (ok == true) await PhotoBook.instance.remove(widget.placement.id);
  }

  Future<void> _open(BuildContext context) async {
    final bytes = await PhotoBook.instance.pictureBytes(widget.placement.id);
    if (!context.mounted || bytes == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
              child: InteractiveViewer(child: Image.memory(bytes, fit: BoxFit.contain))),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('Close'), style: TextStyle(color: Colors.white))),
          ),
        ]),
      ),
    );
  }
}
