/// Shared responsive breakpoints and content column widths.
class AppLayout {
  const AppLayout._();

  /// Upper bound (exclusive) for compact single-column phone layouts.
  static const double compactMaxWidth = 600;

  /// Lower bound (inclusive) for expanded desktop/wide-screen layouts with
  /// persistent sidebars and side panels.
  static const double expandedMinWidth = 1040;

  /// Maximum reading width for the chat timeline on native platforms.
  static const double chatReadingMaxWidth = 720;

  /// Maximum reading width for the chat timeline on wide web viewports.
  static const double chatReadingWebMaxWidth = 860;

  /// Maximum content width for standard settings, directory, and form pages.
  static const double pageMaxWidth = 760;

  /// Maximum width for floating sheets, empty states, and decision panels.
  static const double sheetMaxWidth = 560;

  /// Maximum width for modal dialogs and floating notification banners.
  static const double dialogMaxWidth = 440;

  /// Standard header height for floating navigation bars and page scaffolds.
  static const double headerHeight = 56;

  /// Minimum interactive hit target along either axis.
  static const double minTouchTarget = 44;
}
