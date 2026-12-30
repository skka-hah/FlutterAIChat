import 'package:flutter/material.dart';

import '../../theme/app_theme_context.dart';

/// A silent placeholder in a bounded column. The parent supplies one live
/// status for the operation, regardless of how many shapes it reserves.
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    required this.height,
    this.widthFactor = 1,
    this.alignment = AlignmentDirectional.centerStart,
    this.color,
    this.radius,
  })  : assert(height > 0),
        assert(widthFactor > 0 && widthFactor <= 1),
        assert(radius == null || radius >= 0);

  /// Height of the reserved content in logical pixels.
  final double height;

  /// Fraction of the available width occupied by the shape.
  final double widthFactor;

  /// Placement of the shape within its row.
  final AlignmentGeometry alignment;

  /// Override for a specific content surface, such as a user message.
  final Color? color;

  /// Radius in logical pixels. Defaults to the small surface radius.
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return SizedBox(
      width: double.infinity,
      height: height,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        alignment: alignment,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color ?? spec.structuredSurface,
            borderRadius: BorderRadius.circular(radius ?? spec.core.radius.sm),
          ),
        ),
      ),
    );
  }
}
