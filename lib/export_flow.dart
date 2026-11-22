part of 'week_spread.dart';

/// What to put in the PDF.
enum _ExportKind { week, month, year, notes }

/// "Export as PDF": choose what, build it, and hand it to the system's
/// save dialog.
extension _PdfExport on _WeekPlannerScreenState {
  Future<void> _exportPdf() async {
    final kind = await _chooseExport();
    if (kind == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            CircularProgressIndicator(),
            SizedBox(width: 20),
            Text(tr('Preparing the PDF…')),
          ]),
        ),
      ),
    );
    // Let the dialog paint before the work starts.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      final (bytes, name) = await _buildPdf(kind);
      nav.pop();
      final saved = await FilePicker.saveFile(
        dialogTitle: tr('Save PDF'),
        fileName: name,
        bytes: bytes,
        mimeType: 'application/pdf',
      );
      if (saved != null) messenger.showSnackBar(SnackBar(content: Text(tr('Saved {name}', {'name': name}))));
    } catch (e, st) {
      debugPrint('PDF export failed: $e\n$st');
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(tr("Couldn't make the PDF: {error}", {'error': e}))));
    }
  }

  Future<_ExportKind?> _chooseExport() {
    final sunday = DateTime(_monday.year, _monday.month, _monday.day + 6);
    final week = sunday.month == _monday.month
        ? '${monthDay(_monday)} – ${sunday.day}${L10n.isGerman ? '.' : ''}'
        : '${monthDay(_monday)} – ${monthDay(sunday)}';
    final pages = NotesBook.instance.pages.length;
    final month = _mode == _ViewMode.week
        ? DateTime(_monday.year, _monday.month, _monday.day + 3)
        : _month;
    final year = _mode == _ViewMode.week ? month.year : _month.year;
    Widget tile(_ExportKind k, IconData icon, String title, String sub, {bool enabled = true}) =>
        ListTile(
          enabled: enabled,
          leading: Icon(icon, color: enabled ? _inkColor : _mutedColor),
          title: Text(title),
          subtitle: Text(sub),
          onTap: () => Navigator.pop(context, k),
        );
    return showModalBottomSheet<_ExportKind>(
      context: context,
      backgroundColor: _paperColor,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Align(
                alignment: Alignment.centerLeft,
                child: Text(tr('Export as PDF'),
                    style: TextStyle(fontSize: 16, color: _inkColor))),
          ),
          tile(_ExportKind.week, Icons.view_week_outlined, tr('This week'), week),
          tile(_ExportKind.month, Icons.calendar_view_month_outlined,
              '${monthNames[month.month - 1]} ${month.year}',
              tr('The month overview, then each of its weeks')),
          tile(_ExportKind.year, Icons.calendar_month_outlined, tr('Year {year}', {'year': year}),
              tr('Overview of all twelve months')),
          tile(_ExportKind.notes, Icons.edit_note_outlined, tr('Notes pages'),
              pages == 0 ? tr('No notes pages yet') : tr(pages == 1 ? '{n} page' : '{n} pages', {'n': pages}),
              enabled: pages > 0),
        ]),
      ),
    );
  }

  /// The pages and a file name for [kind].
  Future<(Uint8List, String)> _buildPdf(_ExportKind kind) async {
    final month = _mode == _ViewMode.week
        ? DateTime(_monday.year, _monday.month, _monday.day + 3)
        : _month;
    final year = _mode == _ViewMode.week ? month.year : _month.year;

    // The calendar events the pages show.
    final DateTime from, to;
    switch (kind) {
      case _ExportKind.week:
        from = _monday;
        to = DateTime(_monday.year, _monday.month, _monday.day + 7);
      case _ExportKind.month:
        from = _mondayOf(DateTime(month.year, month.month));
        to = DateTime(month.year, month.month + 1, 8);
      case _ExportKind.year:
        from = DateTime(year);
        to = DateTime(year + 1);
      case _ExportKind.notes:
        from = to = DateTime(year);
    }
    var events = <String, List<CalendarEvent>>{};
    if (kind != _ExportKind.notes && _supported) {
      try {
        if (await _calendar.ensureAccess(prompt: false)) {
          final found = await _calendar.listEvents(from, to);
          events = _groupByDay(from, to.difference(from).inDays, found);
        }
      } catch (e) {
        debugPrint('PDF: events unavailable: $e');
      }
    }

    // Pictures are loaded from the database up front.
    final book = PhotoBook.instance;
    final jpegs = <String, Uint8List>{};
    for (final p in book.all) {
      final b = await book.pictureBytes(p.id);
      if (b != null) jpegs[p.id] = b;
    }

    final area = _bookArea;
    final pageSize = _phone
        ? Size(area.width - 2, area.height - 2)
        : Size((area.width - 3) / 2, area.height - 2);
    final regular = await rootBundle.load('assets/fonts/DejaVuSans.ttf');
    final thin = await rootBundle.load('assets/fonts/DejaVuSans-ExtraLight.ttf');
    Uint8List bytesOf(ByteData d) => d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);

    ExportArt? art(PageArt? a) {
      final bytes = a == null ? null : jpegs[a.photoId];
      return bytes == null ? null : ExportArt(bytes, a!.aspect, a.style);
    }

    final pdf = NotebookPdf(
      font: bytesOf(regular),
      thinFont: bytesOf(thin),
      page: pageSize,
      source: ExportSource(
        events: (d) => events[_key(d)] ?? const [],
        note: (k) => _notes[k] ?? '',
        dayColor: (d) => _dayColors[_key(d)],
        ink: InkBook.instance.strokesOf,
        photos: (k) => [
          for (final p in book.on(k))
            if (jpegs[p.id] != null) (p, jpegs[p.id]!),
        ],
        pages: NotesBook.instance.pages,
        weekArt: (m) => art(ThemeBook.instance
            .resolve([weekScope(m), monthScopeOfWeek(m)])),
        monthArt: (y, m) =>
            art(ThemeBook.instance.resolve([monthScope(y, m)])),
      ),
    );

    String name;
    switch (kind) {
      case _ExportKind.week:
        pdf.addWeek(_monday);
        name = 'calendar-week-${_key(_monday)}';
      case _ExportKind.month:
        pdf.addMonth(month.year, month.month);
        for (var m = _mondayOf(DateTime(month.year, month.month));
            m.isBefore(DateTime(month.year, month.month + 1));
            m = DateTime(m.year, m.month, m.day + 7)) {
          pdf.addWeek(m);
          await Future<void>.delayed(Duration.zero); // keep the spinner turning
        }
        name = 'calendar-${month.year}-${month.month.toString().padLeft(2, '0')}';
      case _ExportKind.year:
        pdf.addYear(year);
        name = 'calendar-$year';
      case _ExportKind.notes:
        pdf.addNotes();
        name = 'calendar-notes';
    }
    return (await pdf.save(), '$name.pdf');
  }
}
