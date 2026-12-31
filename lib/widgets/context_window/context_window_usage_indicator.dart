import 'package:flutter/material.dart';

import '../../models/session/context_window_snapshot.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'context_window_usage_color.dart';
import '../shared/app_press_feedback.dart';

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
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final visibleRatio = snapshot.totalWindowUsageRatio.clamp(0.0, 1.0);
    final percent = (snapshot.totalWindowUsageRatio * 100).round();
    final accent = resolveContextWindowUsageColor(colors, snapshot);

    return Semantics(
      container: true,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      label: '上下文已用 $percent%',
      child: Tooltip(
          message: '查看上下文用量',
          child: Material(
            color: Colors.transparent,
            child: AppPressFeedback(
                pressedScale: 1,
                shape: const StadiumBorder(),
                child: InkWell(
                  highlightColor: Colors.transparent,
                  key: const ValueKey('context-window-usage-indicator'),
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(colors.core.radius.pill),
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: gap.xs, vertical: gap.xxs),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: gap.xxs,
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
                          Text('上下文',
                              style: context.uiType(13,
                                  color: colors.secondaryText)),
                          Text('$percent%',
                              style:
                                  context.uiType(13, weight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                )),
          )),
    );
  }
}
