import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';

/// Keeps a long history boundary readable between the timeline rules.
class ContextBoundaryDivider extends StatelessWidget {
  const ContextBoundaryDivider({
    super.key,
    required this.text,
  });

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final line = Expanded(
      child: Divider(height: 1, color: colors.divider.withValues(alpha: .55)),
    );

    return Padding(
      key: const ValueKey('context-boundary-divider'),
      padding: EdgeInsets.symmetric(vertical: gap.md),
      child: LayoutBuilder(builder: (context, constraints) {
        return Row(children: [
          line,
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * .8),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: gap.md),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: context.uiType(13, color: colors.secondaryText),
              ),
            ),
          ),
          line,
        ]);
      }),
    );
  }
}
