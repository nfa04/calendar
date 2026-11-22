part of 'week_spread.dart';

/// Year overview: twelve small month grids. Two pages of six on wide
/// screens, a single page of 3 x 4 on phones.
class _YearSpread extends StatelessWidget {
  const _YearSpread({
    required this.year,
    required this.events,
    required this.dayColors,
    required this.onDayTap,
    required this.onMonthTap,
  });

  final int year;
  final Map<String, List<CalendarEvent>> events;
  final Map<String, int> dayColors;
  final ValueChanged<DateTime> onDayTap, onMonthTap;

  Widget _grid(List<int> months, int cols) {
    final rows = (months.length / cols).ceil();
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(children: [
        for (var r = 0; r < rows; r++)
          Expanded(
            child: Row(children: [
              for (var c = 0; c < cols; c++)
                Expanded(
                  child: r * cols + c < months.length
                      ? _MiniMonth(
                          month: DateTime(year, months[r * cols + c]),
                          events: events,
                          dayColors: dayColors,
                          onDayTap: onDayTap,
                          onMonthTap: onMonthTap,
                        )
                      : const SizedBox(),
                ),
            ]),
          ),
      ]),
    );
  }

  static final _all = [for (var m = 1; m <= 12; m++) m];

  /// Left and right pages of the two-page layout.
  (Widget, Widget) pages() =>
      (_grid(_all.sublist(0, 6), 2), _grid(_all.sublist(6), 2));

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < 600) {
      return _BookFrame(child: _grid(_all, 3));
    }
    final (left, right) = pages();
    return _Book(left: left, right: right);
  }
}

class _MiniMonth extends StatelessWidget {
  const _MiniMonth({
    required this.month,
    required this.events,
    required this.dayColors,
    required this.onDayTap,
    required this.onMonthTap,
  });

  final DateTime month;
  final Map<String, List<CalendarEvent>> events;
  final Map<String, int> dayColors;
  final ValueChanged<DateTime> onDayTap, onMonthTap;

  @override
  Widget build(BuildContext context) {
    final days = DateTime(month.year, month.month + 1, 0).day;
    final offset = month.weekday - DateTime.monday;
    final today = _key(DateTime.now());

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: LayoutBuilder(builder: (context, box) {
        final cell = (box.maxWidth / 7);
        final font = (cell * 0.5).clamp(7.0, 12.0);
        return Column(
          children: [
            InkWell(
              onTap: () => onMonthTap(month),
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  monthNames[month.month - 1],
                  style: TextStyle(
                      fontSize: (font + 3).clamp(10.0, 15.0),
                      fontWeight: FontWeight.w300,
                      color: _inkColor),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Row(children: [
              for (final l in [for (final d in dayNames) d[0]])
                Expanded(
                  child: Text(l,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: font - 1, color: _mutedColor)),
                ),
            ]),
            for (var w = 0; w < 6; w++)
              Expanded(
                child: Row(children: [
                  for (var d = 0; d < 7; d++)
                    Expanded(child: _cell(w * 7 + d - offset + 1, days, today, font)),
                ]),
              ),
          ],
        );
      }),
    );
  }

  Widget _cell(int day, int days, String today, double font) {
    if (day < 1 || day > days) return const SizedBox();
    final date = DateTime(month.year, month.month, day);
    final k = _key(date);
    final isToday = k == today;
    final color = dayColors[k];
    final hasEvents = (events[k] ?? const []).isNotEmpty;
    return InkWell(
      onTap: () => onDayTap(date),
      child: Container(
        margin: const EdgeInsets.all(0.5),
        decoration: BoxDecoration(
          color: isToday
              ? _accentColor
              : color == null
                  ? null
                  : Palette.day(Color(color)).withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(3),
        ),
        alignment: Alignment.center,
        child: Text('$day',
            style: TextStyle(
                fontSize: font,
                fontWeight: hasEvents ? FontWeight.w700 : FontWeight.w300,
                color: isToday
                    ? _paperColor
                    : date.weekday >= DateTime.saturday
                        ? _mutedColor
                        : _inkColor)),
      ),
    );
  }
}
