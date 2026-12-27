import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';

/// One status for an active settings operation, with a static reduced-motion fallback.
class SettingsActivity extends StatelessWidget {
  const SettingsActivity({super.key, required this.label});

  /// The ongoing operation announced to screen readers.
  final String label;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return Semantics(
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ActionMark(glyph: ActionGlyph.process, running: true, size: 16),
          SizedBox(width: spec.core.spacing.xs),
          Flexible(
              child: Text(label,
                  textAlign: TextAlign.center,
                  style: context.uiType(13, color: spec.secondaryText))),
        ],
      ),
    );
  }
}
