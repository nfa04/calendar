part of 'week_spread.dart';

/// The undated notes pages at the back of the notebook: two pages side by
/// side on a tablet, one on a phone. Each has its own paper, typed text,
/// handwriting and photos.
class NotesPagesView extends StatefulWidget {
  const NotesPagesView({super.key, required this.notes});

  final Notes notes;

  @override
  State<NotesPagesView> createState() => NotesPagesViewState();
}

class NotesPagesViewState extends State<NotesPagesView> {
  /// The first page shown (always even on a tablet, so spreads stay put).
  int _index = 0;

  bool get _phone => MediaQuery.sizeOf(context).width < 600;

  /// Turns to the next or previous page (or spread).
  void shift(int dir) {
    final swiper = _swiper.currentState;
    if (swiper != null) return swiper.turn(dir);
    _turned(dir);
  }

  final _swiper = GlobalKey<_PageSwiperState>();

  int get _step => _phone ? 1 : 2;

  /// The page (or spread) [dir] steps away has slid in.
  void _turned(int dir) {
    final n = NotesBook.instance.pages.length;
    PaperSounds.instance.pageTurn();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _index = _clamp(_index + dir * _step, n));
  }

  int _clamp(int i, int n) {
    // One past the last page is the "add a page" page.
    final max = _phone ? n : n - n % 2;
    final v = i.clamp(0, max);
    return _phone ? v : v - v % 2;
  }

  Future<void> _add(Paper paper) async {
    final page = await NotesBook.instance.add(paper);
    if (!mounted) return;
    final i = NotesBook.instance.pages.indexWhere((p) => p.id == page.id);
    setState(() => _index = _phone ? i : i - i % 2);
  }

  Future<void> _delete(NotePage page) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Delete this page?')),
        content: Text(
            tr('Its writing, text and photos go with it, on every synced device.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Keep'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Delete'))),
        ],
      ),
    );
    if (ok != true) return;
    await NotesBook.instance.remove(page, widget.notes);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: NotesBook.instance,
      builder: (context, _) {
        final pages = NotesBook.instance.pages;
        final first = _clamp(_index, pages.length);
        Widget at(int i) {
          if (i < 0) return const SizedBox.expand();
          if (i < pages.length) {
            final page = pages[i];
            return _NotePageView(
              key: ValueKey(page.id),
              page: page,
              number: i + 1,
              notes: widget.notes,
              onDelete: () => _delete(page),
            );
          }
          return i == pages.length
              ? _AddPage(onAdd: _add)
              : const SizedBox.expand();
        }

        final step = _step;
        final last = _clamp(pages.length + 2, pages.length);
        Widget spread(int i) => _phone
            ? _BookFrame(child: at(i))
            : _Book(left: at(i), right: at(i + 1));
        return PageThemeScope(
          art: ThemeBook.instance.resolve([notesScope]),
          // Slides like the other views, stopping at the first page and
          // at the "add a page" page.
          child: _PageSwiper(
            key: _swiper,
            idAt: (n) => first + n * step,
            page: (n) => spread(first + n * step),
            onTurn: _turned,
            lowest: -(first ~/ step),
            highest: (last - first) ~/ step,
          ),
        );
      },
    );
  }
}

/// The placeholder after the last page, where a new one is started.
class _AddPage extends StatelessWidget {
  const _AddPage({required this.onAdd});

  final ValueChanged<Paper> onAdd;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.note_add_outlined, size: 32, color: _mutedColor),
            const SizedBox(height: 10),
            Text(tr('Add a page'),
                style: TextStyle(fontSize: 16, color: _inkColor)),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final p in Paper.values)
                  ActionChip(
                    label: Text(paperName(p)),
                    onPressed: () => onAdd(p),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NotePageView extends StatefulWidget {
  const _NotePageView({
    super.key,
    required this.page,
    required this.number,
    required this.notes,
    required this.onDelete,
  });

  final NotePage page;
  final int number;
  final Notes notes;
  final VoidCallback onDelete;

  @override
  State<_NotePageView> createState() => _NotePageViewState();
}

class _NotePageViewState extends State<_NotePageView> {
  late final _text =
      TextEditingController(text: widget.notes[widget.page.sectionKey]);

  @override
  void initState() {
    super.initState();
    SyncEngine.instance.applied.addListener(_synced);
  }

  @override
  void dispose() {
    SyncEngine.instance.applied.removeListener(_synced);
    _text.dispose();
    super.dispose();
  }

  /// Another device edited this page's text.
  void _synced() {
    final t = widget.notes[widget.page.sectionKey] ?? '';
    if (t != _text.text) _text.text = t;
  }

  static const _top = 14.0;

  @override
  Widget build(BuildContext context) {
    final key = widget.page.sectionKey;
    return Stack(children: [
      Positioned.fill(
        child: CustomPaint(
            painter: _PaperPainter(widget.page.paper, _ruleColor, _top)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, _top, 20, 36),
        child: ListenableBuilder(
          listenable: InkSettings.instance,
          builder: (context, _) => TextField(
            controller: _text,
            onChanged: (v) => widget.notes[key] = v,
            maxLines: null,
            expands: true,
            stylusHandwritingEnabled: !InkSettings.instance.penOn,
            cursorColor: _accentColor,
            // As tall as the letters, not the whole ruled line.
            cursorHeight: _caretHeight(context, 16, _lineHeight),
            style: TextStyle(
                fontSize: 16,
                color: _inkColor,
                height: _lineFactor(context, _lineHeight, 16)),
            strutStyle: StrutStyle(
                fontSize: 16,
                height: _lineFactor(context, _lineHeight, 16),
                forceStrutHeight: true),
            decoration: const InputDecoration(
              isCollapsed: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
      Positioned.fill(child: SectionPhotos(section: key)),
      Positioned.fill(child: _SectionInk(storageKey: key)),
      // Above the ink, so it can be tapped while the pen is armed.
      Positioned(
        left: 0,
        right: 0,
        bottom: 2,
        child: Row(children: [
          const SizedBox(width: 48),
          Expanded(
            child: Text('${widget.number}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: _mutedColor)),
          ),
          PopupMenuButton<String>(
            tooltip: tr('Page options'),
            icon: Icon(Icons.more_horiz, size: 20, color: _mutedColor),
            onSelected: (v) {
              if (v == 'photo') {
                addPhotoTo(context, key);
              } else if (v == 'delete') {
                widget.onDelete();
              } else {
                NotesBook.instance.setPaper(
                    widget.page.id, Paper.values.firstWhere((p) => p.name == v));
              }
            },
            itemBuilder: (_) => [
              for (final p in Paper.values)
                CheckedPopupMenuItem(
                  value: p.name,
                  checked: widget.page.paper == p,
                  child: Text(paperName(p)),
                ),
              const PopupMenuDivider(),
              PopupMenuItem(value: 'photo', child: Text(tr('Add a photo'))),
              PopupMenuItem(value: 'delete', child: Text(tr('Delete page'))),
            ],
          ),
        ]),
      ),
    ]);
  }
}

/// The printed ruling of a page. Lines sit under each line of text.
class _PaperPainter extends CustomPainter {
  const _PaperPainter(this.paper, this.color, this.top);

  final Paper paper;
  final Color color;
  final double top;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..strokeWidth = 1;
    final rows = <double>[
      for (var y = top + _lineHeight; y < size.height - 24; y += _lineHeight) y,
    ];
    if (rows.isEmpty) return;
    switch (paper) {
      case Paper.blank:
        break;
      case Paper.lined:
        for (final y in rows) {
          canvas.drawLine(Offset(14, y), Offset(size.width - 14, y), line);
        }
      case Paper.grid:
        for (final y in rows) {
          canvas.drawLine(Offset(14, y), Offset(size.width - 14, y), line);
        }
        for (var x = 14.0; x <= size.width - 14; x += _lineHeight) {
          canvas.drawLine(Offset(x, top), Offset(x, rows.last), line);
        }
      case Paper.dotted:
        final dot = Paint()..color = color.withValues(alpha: 1);
        for (final y in rows) {
          for (var x = 14.0; x <= size.width - 14; x += _lineHeight) {
            canvas.drawCircle(Offset(x, y), 1.1, dot);
          }
        }
    }
  }

  @override
  bool shouldRepaint(_PaperPainter old) =>
      old.paper != paper || old.color != color;
}
