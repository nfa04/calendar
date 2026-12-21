import 'dart:ui' show Color;

/// How the ruled lines of a page are drawn.
enum RuleKind { lines, dots }

/// The look of a printout: colours, rules and a few switches the renderer
/// reads instead of hard-coding them. Geometry (page size, row heights) is
/// not part of it, so handwriting and photos stay where they were drawn.
class ExportLook {
  const ExportLook({
    this.paper,
    this.ink = const Color(0xFF1C1C1E),
    this.muted = const Color(0xFF86868B),
    this.rule = const Color(0xFFD8D8DC),
    this.border = true,
    this.spine = true,
    this.rules = RuleKind.lines,
    this.dayTint = true,
    this.showArt = true,
    this.weekdayWash,
    this.dayNumberSize = 22,
    this.fontAsset = 'assets/fonts/DejaVuSans.ttf',
    this.thinFontAsset = 'assets/fonts/DejaVuSans-ExtraLight.ttf',
    this.doubleRule = false,
    this.accent,
    this.tape,
    this.sprig,
    this.bigNumber = false,
    this.corners = false,
  });

  /// Paper colour, or null for plain white (nothing is painted).
  final Color? paper;
  final Color ink, muted, rule;

  /// The rounded border round the book, and the line down its spine.
  final bool border, spine;

  final RuleKind rules;

  /// Whether a day's own colour tints its section.
  final bool dayTint;

  /// Whether week and month pictures are printed.
  final bool showArt;

  /// A soft colour behind each weekday's heading (Monday first), for days
  /// that have no colour of their own.
  final List<Color>? weekdayWash;

  final double dayNumberSize;

  /// Font assets for text and for numerals.
  final String fontAsset, thinFontAsset;

  /// A second hairline under each day's heading.
  final bool doubleRule;

  /// A colour for the heading rule, if it should stand out.
  final Color? accent;

  /// Washi-tape colours (Monday first): a strip over each day's heading.
  final List<Color>? tape;

  /// A little drawn sprig at the end of each day's heading, in this colour.
  final Color? sprig;

  /// A huge faint week number behind a week.
  final bool bigNumber;

  /// Garlands of pine, bells and mistletoe along the pages' edges, and holly
  /// on each day's heading.
  final bool corners;
}

/// The styles offered when exporting.
enum ExportStyle {
  classic('Classic', ExportLook()),
  paper('Paper', ExportLook(
    paper: Color(0xFFF7F1E3),
    ink: Color(0xFF3A3128),
    muted: Color(0xFF8C8070),
    rule: Color(0xFFDDD2BC),
  )),
  minimal('Minimal', ExportLook(
    border: false,
    spine: false,
    rule: Color(0xFFE6E6E9),
    dayNumberSize: 28,
  )),
  dotted('Dotted', ExportLook(
    rules: RuleKind.dots,
    muted: Color(0xFF8A8A90),
    rule: Color(0xFFBDBDC4),
  )),
  pastel('Pastel', ExportLook(
    rule: Color(0xFFE2E2E6),
    weekdayWash: [
      Color(0xFFFBE3E4),
      Color(0xFFFCEBD6),
      Color(0xFFFBF4CF),
      Color(0xFFE2F2DA),
      Color(0xFFD9EEF1),
      Color(0xFFE2E4F6),
      Color(0xFFEBDDF2),
    ],
  )),
  journal('Journal', ExportLook(
    ink: Color(0xFF2B2622),
    muted: Color(0xFF7D7468),
    rule: Color(0xFFDAD3C8),
    fontAsset: 'assets/fonts/NotoSerif.ttf',
    thinFontAsset: 'assets/fonts/NotoSerif-Italic.ttf',
    doubleRule: true,
    dayNumberSize: 24,
  )),
  botanical('Botanical', ExportLook(
    paper: Color(0xFFFAF8F1),
    ink: Color(0xFF2F3A32),
    muted: Color(0xFF7F8A80),
    rule: Color(0xFFDCD9CC),
    sprig: Color(0xFF7C9A7E),
  )),
  editorial('Editorial', ExportLook(
    border: false,
    accent: Color(0xFFC4502D),
    bigNumber: true,
    dayNumberSize: 26,
    rule: Color(0xFFE2E2E6),
  )),
  washi('Washi', ExportLook(
    tape: [
      Color(0xFFF4A6B0),
      Color(0xFFF6C08A),
      Color(0xFFF3DD7A),
      Color(0xFFA9D8A0),
      Color(0xFF9ACFD8),
      Color(0xFFA9AEE0),
      Color(0xFFCDA6DA),
    ],
  )),
  christmas('Christmas', ExportLook(
    paper: Color(0xFFFBF6EC),
    ink: Color(0xFF2A3A2E),
    muted: Color(0xFF7E8A7F),
    rule: Color(0xFFE2D9C8),
    accent: Color(0xFFB3342F),
    corners: true,
  )),
  inkSaver('Ink saver', ExportLook(
    ink: Color(0xFF000000),
    muted: Color(0xFF555555),
    rule: Color(0xFFB0B0B0),
    dayTint: false,
    showArt: false,
  ));

  const ExportStyle(this.label, this.look);
  final String label;
  final ExportLook look;
}
