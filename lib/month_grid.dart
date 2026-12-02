part of 'week_spread.dart';

/// A month as a calendar grid: Monday to Sunday across, one row per week.
/// Wide cells list their events; narrow ones (phones) show a dot each.
class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.events,
    required this.dayColors,
    required this.onDayTap,
    required this.onDayStyle,
  });

  final DateTime month;
  final Map<String, List<CalendarEvent>> events;
  final Map<String, int> dayColors;
  final ValueChanged<DateTime> onDayTap, onDayStyle;

  static const _lineHeight = 13.0;

  @override
  Widget build(BuildContext context) {
    final days = DateTime(month.year, month.month + 1, 0).day;
    final offset = month.weekday - DateTime.monday;
    final weeks = ((offset + days) / 7).ceil();
    final today = _key(AppClock.now());

    return Column(
      children: [
        Row(children: [
          for (var d = 1; d <= 7; d++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  shortDay(d),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 10, color: _mutedColor),
                ),
              ),
            ),
        ]),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: _ruleColor)),
            ),
            child: Column(children: [
              for (var w = 0; w < weeks; w++)
                Expanded(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (var d = 0; d < 7; d++)
                      Expanded(
                        child: _cell(w * 7 + d - offset + 1, days, today, d == 6),
                      ),
                  ]),
                ),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _cell(int day, int days, String today, bool last) {
    final border = Border(
      bottom: BorderSide(color: _ruleColor),
      right: last ? BorderSide.none : BorderSide(color: _ruleColor),
    );
    if (day < 1 || day > days) {
      return DecoratedBox(decoration: BoxDecoration(border: border));
    }
    final date = DateTime(month.year, month.month, day);
    final k = _key(date);
    final isToday = k == today;
    final color = dayColors[k];
    final list = events[k] ?? const <CalendarEvent>[];
    final textColor = date.weekday >= DateTime.saturday ? _mutedColor : _inkColor;

    return InkWell(
      onTap: () => onDayTap(date),
      onLongPress: () => onDayStyle(date),
      child: Container(
        decoration: BoxDecoration(
          color: color == null
              ? null
              : Palette.day(Color(color)).withValues(alpha: 0.6),
          border: border,
        ),
        padding: const EdgeInsets.all(3),
        child: LayoutBuilder(builder: (context, box) {
          final narrow = box.maxWidth < 64;
          final room = ((box.maxHeight - 22) / _lineHeight).floor();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 22,
                height: 18,
                alignment: Alignment.center,
                decoration: isToday
                    ? BoxDecoration(
                        color: _accentColor,
                        borderRadius: BorderRadius.circular(10),
                      )
                    : null,
                child: Text(
                  '$day',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w300,
                    color: isToday ? _paperColor : textColor,
                  ),
                ),
              ),
              if (narrow)
                Padding(
                  padding: const EdgeInsets.only(top: 2, left: 2),
                  child: Wrap(spacing: 2, runSpacing: 2, children: [
                    // One mark per event; with a single calendar there
                    // is no calendar colour, but the mark must still show
                    // (or a day with events would look empty).
                    for (final e in list.take(6))
                      _CalendarChip(
                          CalendarService.instance.calendarColor(e.calendarId) ??
                              _inkColor.withValues(alpha: 0.55)),
                    // More than six: say so rather than look like six.
                    if (list.length > 6)
                      Text('+${list.length - 6}',
                          style: TextStyle(fontSize: 9, height: 1, color: _mutedColor)),
                  ]),
                )
              else if (list.isNotEmpty && room > 0) ...[
                ..._lines(list, room),
              ],
            ],
          );
        }),
      ),
    );
  }

  List<Widget> _lines(List<CalendarEvent> list, int room) {
    // The last line says how many more there are, if they do not all fit.
    final shown = list.length <= room ? list.length : room - 1;
    return [
      for (final e in list.take(shown))
        SizedBox(
          height: _lineHeight,
          child: Text.rich(
            TextSpan(children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _CalendarChip(
                    CalendarService.instance.calendarColor(e.calendarId)),
              ),
              TextSpan(text: e.title.trim().isEmpty ? tr('(No title)') : e.title),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: _inkColor),
          ),
        ),
      if (shown < list.length)
        SizedBox(
          height: _lineHeight,
          child: Text(
            tr('+{n} more', {'n': list.length - shown}),
            maxLines: 1,
            style: TextStyle(fontSize: 10, color: _mutedColor),
          ),
        ),
    ];
  }
}
