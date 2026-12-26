import 'package:flutter/material.dart';

import '../../theme/app_theme_spec.dart';
import '../animations/action_mark.dart';

/// A prompt is paused for the reader, so its marker always stays at rest.
class QuestionStatusLabel extends StatelessWidget {
  const QuestionStatusLabel(this.label, {super.key});

  /// Describes the pending or submitted interaction.
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    return Row(
      children: [
        const ActionMark(glyph: ActionGlyph.question, running: false, size: 16),
        SizedBox(width: colors.core.spacing.xs),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: colors.secondaryText,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
        ),
      ],
    );
  }
}
