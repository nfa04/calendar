import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'calendar/offline_calendar.dart';
import 'l10n.dart';
import 'problems.dart';

/// One line of the status: a [Problem], or the connection notes made from
/// [ConnectionStatus].
class StatusEntry {
  const StatusEntry({
    required this.id,
    required this.message,
    required this.red,
    this.detail,
    this.actionLabel,
    this.action,
    this.dismissible = false,
    this.extras = const [],
  });

  final String id;
  final String message;
  final bool red;
  final String? detail;
  final String? actionLabel;
  final Future<void> Function()? action;
  final bool dismissible;
  final List<ProblemAction> extras;

  /// Everything to show now, most important first: problems (newest first),
  /// then the offline note.
  static List<StatusEntry> current() {
    final out = <StatusEntry>[];
    final conn = ConnectionStatus.instance;
    final waiting = CalendarOutbox.instance.queued.value;
    final waitingText = waiting == 0
        ? ''
        : ' · ${waiting == 1 ? tr('1 change waiting') : tr('{n} changes waiting', {'n': waiting})}';
    for (final p in ProblemCenter.instance.active) {
      out.add(StatusEntry(
        id: p.id,
        message: p.message,
        red: p.level == ProblemLevel.problem,
        detail: p.detail,
        actionLabel: p.action != null ? p.actionLabel : tr('Try again'),
        action: p.action ?? ProblemCenter.instance.retryCalendar,
        dismissible: p.dismissible,
        extras: p.extraActions,
      ));
    }
    if (conn.offline) {
      if (conn.isLong) {
        final mins = AppClock.now().difference(conn.offlineSince!).inMinutes;
        out.add(StatusEntry(
          id: 'connection-long',
          message: '${tr('No connection for {n} minutes. Your events may be out of date.', {'n': mins})}$waitingText',
          red: true,
          actionLabel: tr('Try again'),
          action: ProblemCenter.instance.retryCalendar,
        ));
      } else {
        final ok = conn.lastOk;
        final from = ok == null
            ? tr('Offline · showing saved events')
            : tr('Offline · events from {time}', {'time': timeOf(ok)});
        out.add(StatusEntry(
          id: 'connection',
          message: '$from$waitingText',
          red: false,
          actionLabel: tr('Try again'),
          action: ProblemCenter.instance.retryCalendar,
        ));
      }
    }
    return out;
  }

  void close() {
    if (id == 'connection' || id == 'connection-long') return;
    ProblemCenter.instance.dismiss(id);
  }
}

/// The lasting status line on the book, under the signed-out notice: nothing
/// while all is fine, a grey note when offline, a red one with the reason
/// and a button when something failed. A tap opens all of them with their
/// details.
class StatusLine extends StatefulWidget {
  const StatusLine({super.key});

  @override
  State<StatusLine> createState() => _StatusLineState();
}

class _StatusLineState extends State<StatusLine> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Turns "offline" into a problem once it has lasted long enough.
    _tick = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted && ConnectionStatus.instance.offline) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ProblemCenter.instance,
        ConnectionStatus.instance,
        CalendarOutbox.instance.queued,
      ]),
      builder: (context, _) {
        final entries = StatusEntry.current();
        if (entries.isEmpty) return const SizedBox.shrink();
        final first = entries.first;
        final more = entries.length - 1;
        final colors = _colorsFor(first.red);
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Material(
            key: const ValueKey('status-line'),
            color: colors.bg,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => showProblemDetails(context),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
                child: ConstrainedBox(
                  constraints:
                      BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                            first.red ? Icons.error_outline : Icons.cloud_off_outlined,
                            size: 18,
                            color: colors.fg),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // A long reason scrolls; the button stays in reach.
                            Flexible(
                              child: SingleChildScrollView(
                                child: Text(
                                  more > 0
                                      ? '${first.message} (${tr('+{n} more', {'n': more})})'
                                      : first.message,
                                  style: TextStyle(color: colors.fg),
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Wrap(
                                alignment: WrapAlignment.end,
                                children: [
                                  if (first.extras.isNotEmpty || more > 0)
                                    TextButton(
                                      style: TextButton.styleFrom(
                                          foregroundColor: colors.fg,
                                          minimumSize: const Size(44, 44)),
                                      onPressed: () => showProblemDetails(context),
                                      child: Text(tr('Details')),
                                    ),
                                  ProblemButtons(entry: first, color: colors.fg),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (first.dismissible)
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: IconButton(
                            tooltip: tr('Close'),
                            icon: Icon(Icons.close, size: 18, color: colors.fg),
                            onPressed: first.close,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

({Color bg, Color fg}) _colorsFor(bool red) => red
    ? (bg: const Color(0xFFFBE3E1), fg: const Color(0xFF5C1512))
    : (bg: const Color(0xFFEDEDEF), fg: const Color(0xFF3F3F44));

/// The action button of [entry] (busy while it runs).
class ProblemButtons extends StatefulWidget {
  const ProblemButtons({super.key, required this.entry, this.color});
  final StatusEntry entry;
  final Color? color;

  @override
  State<ProblemButtons> createState() => _ProblemButtonsState();
}

class _ProblemButtonsState extends State<ProblemButtons> {
  bool _busy = false;

  Future<void> _run() async {
    final a = widget.entry.action;
    if (a == null || _busy) return;
    setState(() => _busy = true);
    try {
      await a();
    } catch (e) {
      ProblemCenter.instance.report(Problem(
        id: 'action-${widget.entry.id}',
        source: 'app',
        message: tr('That did not work. Please try again.'),
        detail: '$e',
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    if (e.action == null || e.actionLabel == null) return const SizedBox.shrink();
    return TextButton(
      style: TextButton.styleFrom(
          foregroundColor: widget.color, minimumSize: const Size(44, 44)),
      onPressed: _busy ? null : _run,
      child: Text(e.actionLabel!),
    );
  }
}

/// Every problem with its details, which can be copied.
class ProblemList extends StatelessWidget {
  const ProblemList({super.key, this.shrinkWrap = true});
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ProblemCenter.instance,
        ConnectionStatus.instance,
        CalendarOutbox.instance.queued,
      ]),
      builder: (context, _) {
        final entries = StatusEntry.current();
        if (entries.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(tr('No problems.')),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final e in entries) _ProblemTile(entry: e)],
        );
      },
    );
  }
}

class _ProblemTile extends StatelessWidget {
  const _ProblemTile({required this.entry});
  final StatusEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = _colorsFor(entry.red);
    final copy = '${entry.message}${entry.detail == null ? '' : '\n${entry.detail}'}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: colors.bg,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(entry.message, style: TextStyle(color: colors.fg)),
              if (entry.detail != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SelectableText(entry.detail!,
                      style: TextStyle(color: colors.fg, fontSize: 12)),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                        foregroundColor: colors.fg, minimumSize: const Size(44, 44)),
                    onPressed: () => Clipboard.setData(ClipboardData(text: copy)),
                    child: Text(tr('Copy details')),
                  ),
                  ProblemButtons(entry: entry, color: colors.fg),
                  for (final x in entry.extras)
                    ProblemButtons(
                      color: colors.fg,
                      entry: StatusEntry(
                          id: '${entry.id}/${x.label}',
                          message: entry.message,
                          red: entry.red,
                          actionLabel: x.label,
                          action: x.run),
                    ),
                  if (entry.dismissible)
                    TextButton(
                      style: TextButton.styleFrom(
                          foregroundColor: colors.fg, minimumSize: const Size(44, 44)),
                      onPressed: entry.close,
                      child: Text(tr('Close')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A tap on the status line: all active problems, with copyable details.
Future<void> showProblemDetails(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Problems')),
      content: const SizedBox(
        width: 480,
        child: SingleChildScrollView(child: ProblemList()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
      ],
    ),
  );
}
