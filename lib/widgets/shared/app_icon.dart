import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Standard icon slot sizes in logical pixels, decoupled from the 44px hit target.
class AppIconSize {
  const AppIconSize._();

  /// Inline status marks, badge glyphs, and compact disclosure chevrons.
  static const double xs = 14;

  /// Status indicators, queue actions, search icons, and compact triggers.
  static const double sm = 16;

  /// Default UI actions: toolbar, composer, answer footer, and row disclosures.
  static const double md = 18;

  /// Spacious action tiles and medium alerts.
  static const double lg = 20;

  /// Prominent empty states and standalone focal symbols.
  static const double xl = 24;
}

/// Optical scale factor applied inside a fixed layout slot so glyphs of
/// different ink density appear visually balanced next to each other.
enum AppIconOptical {
  /// Standard open linear glyphs.
  regular(1.0),

  /// Dense or filled geometric shapes (stop square, solid check badges) that
  /// visually overpower neighboring linear icons at the same em-box size.
  compact(0.90),

  /// Thin or low-ink glyphs (chevrons, ellipsis, plus) that read smaller than
  /// surrounding circular/box glyphs at the same em-box size.
  narrow(1.08);

  const AppIconOptical(this.scale);

  final double scale;
}

/// Optically calibrated icon rendered inside a fixed square layout slot.
///
/// The layout box stays exact (`size × size`) so rows and baselines align
/// predictably while the inner glyph is subtly scaled for uniform visible size.
class AppIcon extends StatelessWidget {
  const AppIcon(
    this.icon, {
    super.key,
    this.size = AppIconSize.md,
    this.color,
    this.optical,
    this.semanticLabel,
  });

  final IconData icon;
  final double size;
  final Color? color;
  final AppIconOptical? optical;
  final String? semanticLabel;

  /// Default optical bucket for common Lucide glyph geometries.
  static AppIconOptical opticalFor(IconData icon) {
    if (_compactGlyphs.contains(icon)) return AppIconOptical.compact;
    if (_narrowGlyphs.contains(icon)) return AppIconOptical.narrow;
    return AppIconOptical.regular;
  }

  static final Set<IconData> _compactGlyphs = <IconData>{
    LucideIcons.square,
    LucideIcons.layoutGrid,
    LucideIcons.squareCheck,
    LucideIcons.circleCheck,
  };

  static final Set<IconData> _narrowGlyphs = <IconData>{
    LucideIcons.chevronDown,
    LucideIcons.chevronUp,
    LucideIcons.chevronLeft,
    LucideIcons.chevronRight,
    LucideIcons.plus,
    LucideIcons.ellipsis,
    LucideIcons.check,
    LucideIcons.x,
  };

  @override
  Widget build(BuildContext context) {
    final resolvedOptical = optical ?? opticalFor(icon);
    final glyphSize = size * resolvedOptical.scale;
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: Icon(
          icon,
          size: glyphSize,
          color: color,
          semanticLabel: semanticLabel,
        ),
      ),
    );
  }
}
