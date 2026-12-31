import 'package:flutter/material.dart';

import '../../theme/app_theme_context.dart';
import 'app_press_feedback.dart';

/// A tappable row, header or card region with the shared press feedback.
///
/// Owns its ink layer, so hover and focus stay visible on opaque hosts such
/// as the chat timeline, and leaves the pressed state to [AppPressFeedback].
class AppPressable extends StatelessWidget {
  const AppPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
    this.pressedScale = 1,
    this.tintColor,
    this.inkKey,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Defaults to the theme's control radius.
  final BorderRadius? borderRadius;

  /// Rows and cards keep 1. Standalone buttons may use 0.97.
  final double pressedScale;
  final Color? tintColor;

  /// Key for the underlying [InkWell], for tests and focus lookups.
  final Key? inkKey;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ??
        BorderRadius.circular(context.appThemeSpec.core.radius.md);
    return AppPressFeedback(
      enabled: onTap != null || onLongPress != null,
      pressedScale: pressedScale,
      shape: RoundedRectangleBorder(borderRadius: radius),
      tintColor: tintColor,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: inkKey,
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: radius,
          highlightColor: Colors.transparent,
          child: child,
        ),
      ),
    );
  }
}
