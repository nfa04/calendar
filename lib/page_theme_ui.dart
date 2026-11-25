part of 'week_spread.dart';

/// "Page picture": choose, change or remove the picture of the open week or
/// month, and how pictures are shown.
extension _PageThemeUi on _WeekPlannerScreenState {
  Future<void> _openThemeSheet() {
    final week = _mode == _ViewMode.week;
    // Year and notes pages have a single picture of their own.
    final single = switch (_mode) {
      _ViewMode.year => (yearScope(_month.year), '${_month.year}'),
      _ViewMode.notebook => (notesScope, tr('Notes')),
      _ => null,
    };
    final monthScopeKey = week
        ? monthScopeOfWeek(_monday)
        : monthScope(_month.year, _month.month);
    final thu = DateTime(_monday.year, _monday.month, _monday.day + 3);
    final monthDate = week ? thu : _month;
    final monthLabel = '${monthNames[monthDate.month - 1]} ${monthDate.year}';
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: _paperColor,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge(
              [ThemeBook.instance, PhotoBook.instance, EffectsSettings.instance]),
          builder: (context, _) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (week) ...[
                  _ThemeRow(
                    title: tr('This week'),
                    scope: weekScope(_monday),
                    inherits: monthScopeKey,
                  ),
                  const SizedBox(height: 8),
                ],
                if (single != null)
                  _ThemeRow(title: single.$2, scope: single.$1)
                else
                _ThemeRow(
                  title: week ? tr('The month ({month})', {'month': monthLabel}) : monthLabel,
                  scope: monthScopeKey,
                ),
                const SizedBox(height: 16),
                Text(tr('SHOWN AS'),
                    style: TextStyle(
                        fontSize: 11, letterSpacing: 1.2, color: _mutedColor)),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeStyle>(
                    showSelectedIcon: false,
                    segments: [
                      for (final s in ThemeStyle.values)
                        ButtonSegment(value: s, label: Text(tr(s.label))),
                    ],
                    selected: {EffectsSettings.instance.themeStyle},
                    onSelectionChanged: (v) =>
                        EffectsSettings.instance.setThemeStyle(v.first),
                  ),
                ),
                if (week) ...[
                  const SizedBox(height: 10),
                  Text(
                      tr('A week without its own picture shows its month\'s.'),
                      style: TextStyle(fontSize: 12, color: _mutedColor)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One line of the sheet: a thumbnail and the buttons for a week or month.
class _ThemeRow extends StatelessWidget {
  const _ThemeRow({required this.title, required this.scope, this.inherits});

  final String title;
  final String scope;

  /// For a week: the month scope it falls back on.
  final String? inherits;

  @override
  Widget build(BuildContext context) {
    final own = ThemeBook.instance.has(scope);
    final art = ThemeBook.instance.resolve([scope]);
    final fallback = !own && inherits != null && ThemeBook.instance.has(inherits!);
    return Row(children: [
      Container(
        width: 64,
        height: 40,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: _ruleColor),
        ),
        child: art == null
            ? Icon(Icons.image_not_supported_outlined, size: 18, color: _mutedColor)
            : ThemePicture(art: art),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 15, color: _inkColor)),
          Text(
              own
                  ? tr('Has its own picture')
                  : fallback
                      ? tr('Uses the month\'s picture')
                      : tr('No picture'),
              style: TextStyle(fontSize: 12, color: _mutedColor)),
        ]),
      ),
      if (own)
        IconButton(
          tooltip: tr('Remove picture'),
          icon: Icon(Icons.delete_outline, color: _mutedColor),
          onPressed: () => ThemeBook.instance.clear(scope),
        ),
      TextButton(
        onPressed: () async {
          final picked = await pickPicture(context);
          if (picked != null) {
            await ThemeBook.instance.set(scope, picked.$1, picked.$2);
          }
        },
        child: Text(own ? tr('Change') : tr('Choose')),
      ),
    ]);
  }
}
