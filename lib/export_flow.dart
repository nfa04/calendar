part of 'week_spread.dart';

/// What to put in the PDF.
enum _ExportKind { week, month, year, notes }

/// She chose not to export without events.
class _ExportCancelled implements Exception {
  const _ExportCancelled();
}

/// "Export as PDF": choose what, build it, and hand it to the system's
/// save dialog.
extension _PdfExport on _WeekPlannerScreenState {
  Future<void> _exportPdf() async {
    final choice = await _chooseExport();
    if (choice == null || !mounted) return;
    final (kind, style) = choice;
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
      final (bytes, name) = await _buildPdf(kind, style);
      nav.pop();
      final saved = await FilePicker.saveFile(
        dialogTitle: tr('Save PDF'),
        fileName: name,
        bytes: bytes,
        mimeType: 'application/pdf',
      );
      if (saved != null) messenger.showSnackBar(SnackBar(content: Text(tr('Saved {name}', {'name': name}))));
    } on _ExportCancelled {
      nav.pop();
    } catch (e, st) {
      debugPrint('PDF export failed: $e\n$st');
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(tr("Couldn't make the PDF: {error}", {'error': e}))));
    }
  }

  Future<(_ExportKind, ExportStyle)?> _chooseExport() {
    final sunday = DateTime(_monday.year, _monday.month, _monday.day + 6);
    final week = sunday.month == _monday.month
        ? '${monthDay(_monday)} – ${sunday.day}${L10n.isGerman ? '.' : ''}'
        : '${monthDay(_monday)} – ${monthDay(sunday)}';
    final pages = NotesBook.instance.pages.length;
    final month = _mode == _ViewMode.week
        ? DateTime(_monday.year, _monday.month, _monday.day + 3)
        : _month;
    final year = _mode == _ViewMode.week ? month.year : _month.year;
    var style = EffectsSettings.instance.exportStyle;
    return showModalBottomSheet<(_ExportKind, ExportStyle)>(
      context: context,
      backgroundColor: _paperColor,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Widget tile(_ExportKind k, IconData icon, String title, String sub,
                {bool enabled = true}) =>
            ListTile(
              enabled: enabled,
              leading: Icon(icon, color: enabled ? _inkColor : _mutedColor),
              title: Text(title),
              subtitle: Text(sub),
              onTap: () {
                EffectsSettings.instance.setExportStyle(style);
                Navigator.pop(context, (k, style));
              },
            );
        return SafeArea(
          child: SingleChildScrollView(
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
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 6),
            child: Align(
                alignment: Alignment.centerLeft,
                child: Text(tr('Style'),
                    style: TextStyle(fontSize: 13, color: _mutedColor))),
          ),
          SizedBox(
            height: 124,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              children: [
                for (final st in ExportStyle.values)
                  StyleCard(
                    style: st,
                    selected: st == style,
                    ink: _inkColor,
                    muted: _mutedColor,
                    onTap: () => setSheet(() => style = st),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ]),
          ),
        );
      }),
    );
  }

  /// Tells her the events could not be read; whether to export anyway.
  Future<bool> _askExportAnyway(String message) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(message),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
              TextButton(
                  onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Export anyway'))),
            ],
          ),
        ) ??
        false;
  }

  /// The pages and a file name for [kind].
  Future<(Uint8List, String)> _buildPdf(_ExportKind kind, ExportStyle style) async {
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
      String? failure;
      try {
        if (await _calendar.ensureAccess(prompt: false)) {
          final r = await CalendarService.instance.readEvents(from, to);
          // By calendar date: across a clock change a span of days is not
          // a whole number of 24-hour days.
          final days = calendarDaysBetween(from, to);
          events = _groupByDay(from, days, r.events);
          if (r.problem != null) {
            failure = tr(
                'Some calendar events could not be read right now. The PDF may be missing events or show older ones.');
          }
        }
      } catch (e) {
        debugPrint('PDF: events unavailable: $e');
        failure = tr('Calendar events could not be read. The PDF would have no events.');
      }
      if (failure != null && !await _askExportAnyway(failure)) {
        throw const _ExportCancelled();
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
    final regular = await rootBundle.load(style.look.fontAsset);
    final thin = await rootBundle.load(style.look.thinFontAsset);
    Uint8List bytesOf(ByteData d) => d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);

    ExportArt? art(PageArt? a) {
      final bytes = a == null ? null : jpegs[a.photoId];
      return bytes == null ? null : ExportArt(bytes, a!.aspect, a.style);
    }

    var infos = <CalendarInfo>[];
    if (kind != _ExportKind.notes && _supported) {
      try {
        infos = await CalendarService.instance.listCalendars();
      } catch (e) {
        debugPrint('PDF: calendars unavailable: $e');
      }
    }
    final byId = {for (final c in infos) c.id: c};
    final pdf = NotebookPdf(
      font: bytesOf(regular),
      thinFont: bytesOf(thin),
      page: pageSize,
      style: style,
      source: ExportSource(
        calendar: infos.length > 1 ? (id) => byId[id] : null,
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
