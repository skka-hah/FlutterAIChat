import 'package:flutter/material.dart';

import '../../models/session/context_window_snapshot.dart';
import '../../theme/app_theme_spec.dart';
import '../../theme/app_typography.dart';
import 'context_window_usage_color.dart';

/// Context usage and access to the detailed breakdown from model selection.
///
/// The UI keeps a very light visual footprint while still exposing the current
/// fill percentage directly to the user and preserving tap access to details.
class ContextWindowUsageIndicator extends StatelessWidget {
  const ContextWindowUsageIndicator({
    super.key,
    required this.snapshot,
    required this.onTap,
  });

  /// Snapshot that drives the visible percentage and progress ring.
  final ContextWindowSnapshot snapshot;

  /// Triggered when the user opens the detailed context window breakdown.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final visibleRatio = snapshot.totalWindowUsageRatio.clamp(0.0, 1.0);
    final percent = (snapshot.totalWindowUsageRatio * 100).round();
    final accent = resolveContextWindowUsageColor(colors, snapshot);

    return Semantics(
      container: true,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      label: '上下文已用 $percent%',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('context-window-usage-indicator'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      value: visibleRatio,
                      strokeWidth: 2,
                      backgroundColor:
                          colors.secondaryText.withValues(alpha: 0.12),
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text('上下文 ',
                      style: AppTypography.uiStyle(
                        color: colors.secondaryText,
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        height: 1.2,
                      )),
                  Text(
                    '$percent%',
                    style: AppTypography.uiStyle(
                      color: colors.primaryText,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
