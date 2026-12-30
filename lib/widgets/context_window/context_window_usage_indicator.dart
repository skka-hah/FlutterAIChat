import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// Opens the breakdown without requesting a usage estimate in the picker.
class ContextWindowUsageButton extends StatelessWidget {
  const ContextWindowUsageButton({super.key, required this.onTap});

  /// Explicitly opens the detailed context window breakdown.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const ValueKey('context-window-usage-indicator'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(colors.core.radius.pill),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: gap.xs,
              vertical: gap.xxs,
            ),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: gap.xxs,
              children: [
                Icon(Icons.donut_large_rounded,
                    size: 16, color: colors.secondaryText),
                Text('上下文用量',
                    style: context.uiType(13, color: colors.secondaryText)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
