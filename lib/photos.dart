import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as im;

import 'l10n.dart';
import 'problems.dart';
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

  PhotoPlacement copyWith({
    double? x,
    double? y,
    double? width,
    double? rotation,
  }) => PhotoPlacement(
    id: id,
    section: section,
    x: x ?? this.x,
    y: y ?? this.y,
    width: width ?? this.width,
    rotation: rotation ?? this.rotation,
    aspect: aspect,
  );

  String toJson() => jsonEncode({
    's': section,
    'x': x,
    'y': y,
    'w': width,
    'r': rotation,
    'a': aspect,
  });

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
    var unreadable = 0;
    (await store.loadPhotoMeta()).forEach((id, json) {
      final p = PhotoPlacement.fromJson(id, json);
      if (p != null) {
        _placements[id] = p;
      } else {
        unreadable++; // the row stays in the database, untouched
      }
    });
    const problem = 'photos-unreadable';
    if (unreadable == 0) {
      ProblemCenter.instance.clear(problem);
    } else {
      ProblemCenter.instance.report(Problem(
        id: problem,
        source: 'notes',
        message: unreadable == 1
            ? tr('1 photo could not be read.')
            : tr('{n} photos could not be read.', {'n': unreadable}),
        level: ProblemLevel.problem,
      ));
    }
  }

  final _failed = <String>{};

  /// Whether the picture could not be loaded (shown as a placeholder).
  bool failed(String id) => _failed.contains(id);

  /// Tries to load a picture that failed again.
  void retry(String id) {
    _failed.remove(id);
    _pictures.remove(id);
    notifyListeners();
  }

  List<PhotoPlacement> on(String section) => [
    for (final p in _placements.values)
      if (p.section == section) p,
  ];

  PhotoPlacement? operator [](String id) => _placements[id];

  Iterable<PhotoPlacement> get all => _placements.values;

  /// The photo whose handles are showing, if any.
  String? selected;

  /// Ticks when photos settle (added, let go of, removed, selected), not on
  /// every frame of a drag: pages size their days from this, and resizing a
  /// day while a finger moves the photo in it would fight the finger.
  final laidOut = ValueNotifier(0);

  /// Fingers currently down on photos. While any are, a pinch belongs to the
  /// photo and must not also zoom the calendar.
  int _fingers = 0;
  bool get touched => _fingers > 0;

  /// Pointers that came down on a photo (its controls included), so a tap
  /// there isn't taken by [PhotoDeselect] as a tap beside it.
  final _onPhoto = <int>{};

  void select(String? id) {
    selected = id;
    laidOut.value++;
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
      }).catchError((Object e) {
        _loading.remove(id);
        _failed.add(id);
        notifyListeners();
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
    final id = List.generate(
      8,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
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
    laidOut.value++;
    notifyListeners();
  }

  /// Stores a picture used as a week's or month's theme. It is a photo that
  /// belongs to no page, so it syncs like the others but is never stuck on one.
  Future<String> addTheme(Uint8List jpeg, double aspect) async {
    final rnd = math.Random();
    final id = List.generate(
      8,
      (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final p = PhotoPlacement(
      id: id,
      section: themeSection,
      x: 0.5,
      y: 0.5,
      width: 1,
      rotation: 0,
      aspect: aspect,
    );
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
    laidOut.value++;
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
    laidOut.value++;
    notifyListeners();
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get metaKeys => _placements.keys;
  Future<List<String>> pictureKeys() async =>
      await _store?.photoDataIds() ?? [];
  String? metaJson(String id) => _placements[id]?.toJson();
  Future<Uint8List?> pictureBytes(String id) async =>
      _pictures[id] ?? await _store?.loadPhotoData(id);

  Future<void> applyMeta(String id, Uint8List? bytes) async {
    final p = bytes == null
        ? null
        : PhotoPlacement.fromJson(id, utf8.decode(bytes));
    if (p == null) {
      _placements.remove(id);
      _pictures.remove(id);
      await _store?.savePhotoMeta(id, null);
    } else {
      _placements[id] = p;
      await _store?.savePhotoMeta(id, p.toJson());
    }
    laidOut.value++;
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
  return (
    Uint8List.fromList(im.encodeJpg(img, quality: 80)),
    img.width / img.height,
  );
}

/// [shrink] for the web: the browser decodes and scales the picture (fast,
/// off the Dart thread); only the small result is encoded as JPEG here.
Future<(Uint8List, double)?> shrinkInBrowser(Uint8List raw) async {
  try {
    // Not ImageDescriptor: on the web its width and height always throw, which
    // sent every photo down the slow path below. This also lets the browser
    // read what it can show itself, such as HEIC in Safari.
    final buffer = await ui.ImmutableBuffer.fromUint8List(raw);
    final codec = await ui.instantiateImageCodecWithSize(buffer,
        getTargetSize: (w, h) {
      final longest = math.max(w, h);
      if (longest <= PhotoBook.maxEdge) return ui.TargetImageSize(width: w, height: h);
      final scale = PhotoBook.maxEdge / longest;
      return ui.TargetImageSize(
          width: math.max(1, (w * scale).round()),
          height: math.max(1, (h * scale).round()));
    });
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final (iw, ih) = (image.width, image.height);
    image.dispose();
    codec.dispose();
    if (data == null) return null;
    final img = im.Image.fromBytes(
        width: iw,
        height: ih,
        bytes: data.buffer,
        numChannels: 4,
        order: im.ChannelOrder.rgba);
    return (Uint8List.fromList(im.encodeJpg(img, quality: 80)), iw / ih);
  } catch (_) {
    return shrink(raw); // a format the browser can't read: the slow way
  }
}

const _pictureChannel = MethodChannel('org.nfa04.calendar/picture');

/// [shrink] for what the Mac file dialog hands over but Dart can't read,
/// such as HEIC photos from an iPhone: macOS turns it into an upright JPEG.
/// Null anywhere else, or if macOS can't read it either.
Future<(Uint8List, double)?> shrinkOnMac(Uint8List raw) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return null;
  final jpeg = await _pictureChannel.invokeMethod<Uint8List>(
      'toJpeg', {'bytes': raw, 'maxEdge': PhotoBook.maxEdge});
  return jpeg == null ? null : compute(shrink, jpeg);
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
        assetRepresentationMode: DarwinAssetRepresentationMode.compatible,
      ),
    );
    if (picked.isEmpty) return null;
    final raw = await picked.first.readAsBytes();
    // A browser has no second thread for compute(): the page would freeze
    // while a big photo is decoded in Dart, so it decodes it itself.
    final small = kIsWeb
        ? await shrinkInBrowser(raw)
        : await compute(shrink, raw) ?? await shrinkOnMac(raw);
    if (small == null) throw 'not an image';
    return small;
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(tr("Couldn't use that picture."))),
    );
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
  const SectionPhotos({
    super.key,
    required this.section,
    this.keepInside = false,
  });

  final String section;

  /// Photos stay within the top and bottom of the area (phones, where the
  /// day is sized to hold its photos, so where one sits on it doesn't
  /// change the day's height).
  final bool keepInside;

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
                  areaKey: _area,
                  keepInside: widget.keepInside,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Lets go of the selected photo when the user taps anywhere that isn't a
/// photo. Only a tap: a drag or scroll that starts beside it keeps it.
class PhotoDeselect extends StatefulWidget {
  const PhotoDeselect({super.key, required this.child});

  final Widget child;

  @override
  State<PhotoDeselect> createState() => _PhotoDeselectState();
}

class _PhotoDeselectState extends State<PhotoDeselect> {
  final _downAt = <int, Offset>{};

  @override
  Widget build(BuildContext context) {
    final book = PhotoBook.instance;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _downAt[e.pointer] = e.position,
      onPointerMove: (e) {
        final from = _downAt[e.pointer];
        if (from != null && (e.position - from).distance > kTouchSlop) {
          _downAt.remove(e.pointer);
        }
      },
      onPointerUp: (e) {
        final tapped = _downAt.remove(e.pointer) != null;
        final onPhoto = book._onPhoto.remove(e.pointer);
        if (tapped && !onPhoto && book.selected != null) book.select(null);
      },
      onPointerCancel: (e) {
        _downAt.remove(e.pointer);
        book._onPhoto.remove(e.pointer);
      },
      child: widget.child,
    );
  }
}

/// The white edge around a printed photo, in logical pixels.
const photoBorder = 5.0;

class _PhotoTile extends StatefulWidget {
  const _PhotoTile({
    super.key,
    required this.placement,
    required this.area,
    required this.areaKey,
    this.keepInside = false,
  });

  final PhotoPlacement placement;
  final Size area;
  final GlobalKey areaKey;
  final bool keepInside;

  @override
  State<_PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<_PhotoTile> {
  // Pinch (two fingers) start values.
  double _startWidth = 0, _startRotation = 0;
  // Handle drag: where the finger was relative to the photo's centre.
  Offset _handleFrom = Offset.zero;
  // True while the corner handle is held, so the photo's own drag/pinch
  // doesn't also move the photo.
  bool _resizing = false;

  static const _selectColor = Color(0xFF3B82F6);

  // The controls of the selected photo are drawn in the overlay, over the
  // photo: a photo may stick out of its day, and a touch outside a widget's
  // parent never reaches it, so a handle drawn in place there could not be
  // dragged.
  final _portal = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    _portal.show();
  }

  // Fingers down on this photo, so they are let go of if it disappears.
  int _down = 0;
  // Where the first finger came down: a drag is only recognised once the
  // finger has moved a little, and the photo catches up with that bit.
  Offset? _downAt;

  void _finger(int d) {
    if (_down + d < 0) return;
    _down += d;
    PhotoBook.instance._fingers += d;
  }

  @override
  void dispose() {
    PhotoBook.instance._fingers -= _down;
    super.dispose();
  }

  Offset? _pointer(Offset global) {
    final box = widget.areaKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(global);
  }

  Offset get _centre => Offset(
    widget.placement.x * widget.area.width,
    _yOf(widget.placement) * widget.area.height,
  );

  /// Height of the photo [p] on this area, white edge included.
  double _heightOf(PhotoPlacement p) {
    final w = (p.width * widget.area.width).clamp(28.0, 4000.0);
    return (w - 2 * photoBorder) / p.aspect + 2 * photoBorder;
  }

  /// [p]'s centre, as a fraction of the area's height: kept so the photo
  /// stays inside, if it should and fits.
  double _yOf(PhotoPlacement p) {
    final areaH = widget.area.height;
    final half = _heightOf(p) / 2;
    if (!widget.keepInside || areaH <= 2 * half) return p.y.clamp(0.0, 1.0);
    return p.y.clamp(half / areaH, 1 - half / areaH);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.placement, area = widget.area;
    final book = PhotoBook.instance;
    final w = (p.width * area.width).clamp(28.0, 4000.0);
    final h = (w - 2 * photoBorder) / p.aspect + 2 * photoBorder;
    final bytes = book.failed(p.id) ? null : book.picture(p.id);
    final selected = book.selected == p.id;
    return Positioned(
      left: p.x * area.width - w / 2,
      top: _yOf(p) * area.height - h / 2,
      width: w,
      height: h,
      // Not a CompositedTransformFollower: a tooltip of the controls can't
      // tell where it is through one (an assertion on desktop, on hover).
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _portal,
        overlayChildBuilder: (context, info) => selected
            ? _overlayControls(context, info.childPaintTransform, w, h)
            : const SizedBox.shrink(),
        child: Listener(
          onPointerDown: (e) {
            if (_down == 0) _downAt = e.position;
            book._onPhoto.add(e.pointer);
            _finger(1);
          },
          onPointerUp: (_) => _finger(-1),
          onPointerCancel: (_) => _finger(-1),
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              TapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    TapGestureRecognizer.new,
                    (r) => r.onTap = () {
                      if (book.failed(p.id)) book.retry(p.id);
                      book.select(selected ? null : p.id);
                    },
                  ),
              // A selected photo takes the finger from the page's scrolling and
              // swiping as soon as it moves; an unselected one lets the page
              // scroll past it.
              if (selected)
                _EagerScale: GestureRecognizerFactoryWithHandlers<_EagerScale>(
                  _EagerScale.new,
                  _setUpScale,
                )
              else
                ScaleGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(
                      ScaleGestureRecognizer.new,
                      _setUpScale,
                    ),
            },
            child: Transform.rotate(
              angle: p.rotation,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // The print, glued flat: a thin tight shadow.
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xFFFDFCF8),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 2,
                            offset: const Offset(0.5, 1),
                          ),
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 6,
                            offset: const Offset(1, 2),
                          ),
                        ],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(photoBorder),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            bytes == null
                                ? ColoredBox(
                                    color: Palette.rule,
                                    child: book.failed(p.id)
                                        ? const Center(child: Icon(Icons.refresh))
                                        : null,
                                  )
                                : Image.memory(
                                    bytes,
                                    fit: BoxFit.cover,
                                    cacheWidth: (w * 2).round(),
                                    gaplessPlayback: true,
                                    errorBuilder: (_, _, _) => ColoredBox(
                                      color: Palette.rule,
                                      child: GestureDetector(
                                        onTap: () => book.retry(p.id),
                                        child: const Center(child: Icon(Icons.refresh)),
                                      ),
                                    ),
                                  ),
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
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// [_controls] in the overlay, over the photo, turned with it. [onPage] is
  /// where the photo (unturned) is in the overlay; Flutter works it out again
  /// every frame, so the controls follow the page when it scrolls.
  Widget _overlayControls(
    BuildContext context,
    Matrix4 onPage,
    double w,
    double h,
  ) => Stack(
    children: [
      Positioned(
        left: 0,
        top: 0,
        width: w,
        height: h,
        child: Transform(
          transform: onPage,
          child: Transform.rotate(
            angle: widget.placement.rotation,
            child: Listener(
              // Not added to PhotoBook._onPhoto: these touches never reach
              // PhotoDeselect, which would take it out again.
              onPointerDown: (e) {
                if (_down == 0) _downAt = e.position;
                _finger(1);
              },
              onPointerUp: (_) => _finger(-1),
              onPointerCancel: (_) => _finger(-1),
              // A drag that starts on a button still moves the photo, as it
              // did when they were part of it (on a phone they cover much of
              // it).
              child: RawGestureDetector(
                gestures: {
                  _EagerScale: GestureRecognizerFactoryWithHandlers<_EagerScale>(
                    _EagerScale.new,
                    _setUpScale,
                  ),
                },
                child: SizedBox(
                  width: w,
                  height: h,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: _controls(context, w),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );

  /// Pinch to resize and turn, drag to move.
  void _setUpScale(ScaleGestureRecognizer r) {
    final book = PhotoBook.instance;
    r
      ..onStart = (d) {
        _startWidth = widget.placement.width;
        _startRotation = widget.placement.rotation;
        final from = _downAt;
        if (_resizing || from == null || d.pointerCount != 1) return;
        final lost = d.focalPoint - from;
        final area = widget.area;
        book.adjust(
          widget.placement.id,
          (c) => c.copyWith(
            x: (c.x + lost.dx / area.width).clamp(0.0, 1.0),
            y: _yOf(c.copyWith(y: _yOf(c) + lost.dy / area.height)),
          ),
        );
      }
      ..onUpdate = (d) {
        if (_resizing) return;
        final area = widget.area;
        book.adjust(
          widget.placement.id,
          (c) {
            final sized = c.copyWith(
              width: (_startWidth * d.scale).clamp(_minWidth, 0.9),
              rotation: _startRotation + d.rotation,
            );
            return sized.copyWith(
              x: (c.x + d.focalPointDelta.dx / area.width).clamp(0.0, 1.0),
              y: _yOf(
                sized.copyWith(
                  y: _yOf(c) + d.focalPointDelta.dy / area.height,
                ),
              ),
            );
          },
        );
      }
      ..onEnd = (_) => book.commit(widget.placement.id);
  }

  /// Smallest width, as a fraction of the page. The controls shrink to fit.
  static const _minWidth = 0.08;

  List<Widget> _controls(BuildContext context, double w) {
    final bs = (w / 5).clamp(18.0, 26.0);
    final hs = (w / 3.5).clamp(20.0, 32.0);
    final p = widget.placement;
    // Thumb-sized where the photo is big enough, never more than half of it.
    final touch = math.max(hs, math.min(44.0, math.min(w, w / p.aspect) / 2));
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
            boxShadow: const [
              BoxShadow(color: Color(0x44000000), blurRadius: 3),
            ],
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
              border: Border.all(color: _selectColor, width: 1.5),
            ),
          ),
        ),
      ),
      Positioned(
        left: 5,
        top: 5,
        child: Row(
          children: [
            button(Icons.fullscreen, tr('View'), () => _open(context)),
            button(
              Icons.delete_outline,
              tr('Remove'),
              () => _confirmRemove(context),
            ),
            button(
              Icons.check,
              tr('Done'),
              () => PhotoBook.instance.select(null),
            ),
          ],
        ),
      ),
      // Drag the corner to make the photo bigger or smaller and turn it. Raw
      // pointer events, so no gesture contest with the photo's own pinch/drag
      // can swallow it on a touch screen; the touch area is thumb-sized.
      Positioned(
        // Kept inside the photo: a touch outside its box never reaches it.
        // (In the overlay, so the part of the photo outside its day counts.)
        right: 0,
        bottom: 0,
        child: Tooltip(
          message: tr('Drag to resize'),
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              final at = _pointer(e.position);
              if (at == null) return;
              _resizing = true;
              _handleFrom = at - _centre;
              _startWidth = p.width;
              _startRotation = p.rotation;
            },
            onPointerMove: (e) {
              final at = _pointer(e.position);
              if (!_resizing || at == null || _handleFrom.distance < 1) return;
              final v = at - _centre;
              // How much further from (or nearer to) the middle than where
              // the finger started, and how far round it has swung.
              final scale = v.distance / _handleFrom.distance;
              final turn =
                  math.atan2(v.dy, v.dx) -
                  math.atan2(_handleFrom.dy, _handleFrom.dx);
              PhotoBook.instance.adjust(
                p.id,
                (c) => c.copyWith(
                  width: (_startWidth * scale).clamp(_minWidth, 0.9),
                  rotation: _startRotation + turn,
                ),
              );
            },
            onPointerUp: (_) => _endResize(p.id),
            onPointerCancel: (_) => _endResize(p.id),
            child: SizedBox(
              width: touch,
              height: touch,
              child: Center(
                child: Container(
                  width: hs,
                  height: hs,
                  decoration: BoxDecoration(
                    color: _selectColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [
                      BoxShadow(color: Color(0x55000000), blurRadius: 3),
                    ],
                  ),
                  child: Icon(
                    Icons.open_in_full,
                    size: hs * 0.47,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  void _endResize(String id) {
    if (!_resizing) return;
    _resizing = false;
    PhotoBook.instance.commit(id);
  }

  Future<void> _confirmRemove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove this photo?')),
        content: Text(tr('It is removed from every synced device too.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Keep')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Remove')),
          ),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: InteractiveViewer(
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('Close'), style: TextStyle(color: Colors.white)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A pinch/drag that wins as soon as a finger moves a little, before the
/// page's scrolling or swiping (which wait for a longer move) can claim it.
/// A tap still goes to the buttons on the photo, as it barely moves.
class _EagerScale extends ScaleGestureRecognizer {
  final _downAt = <int, Offset>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downAt[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    final from = _downAt[event.pointer];
    if (event is PointerMoveEvent &&
        from != null &&
        (event.position - from).distance > 4) {
      _downAt.clear();
      resolve(GestureDisposition.accepted);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downAt.remove(event.pointer);
    }
  }
}
