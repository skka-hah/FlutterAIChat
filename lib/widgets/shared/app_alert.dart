import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// A persistent inline error with room for a separate recovery action.
class AppAlert extends StatelessWidget {
  const AppAlert({super.key, required this.message, this.action});

  /// A safe, user-facing explanation of the failure.
  final String message;

  /// Optional action for the affected operation, such as retry.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Material(
      color: spec.toolExceptionSurface,
      borderRadius: BorderRadius.circular(spec.core.radius.md),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
        child: Wrap(
          spacing: gap.sm,
          runSpacing: gap.xxs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(message,
                  style: context.uiType(14, color: spec.semantic.state.error)),
            ),
            if (action case final button?) button,
          ],
        ),
      ),
    );
  }
}
