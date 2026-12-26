import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import 'tool_status_badge.dart';

/// Common action, target and result line for compact and expandable tools.
class ToolActivityLine extends StatelessWidget {
  const ToolActivityLine({
    super.key,
    required this.action,
    required this.target,
    required this.status,
    required this.statusColor,
    required this.running,
    required this.toolName,
    this.targetHint,
    this.expanded,
  });

  final String action;
  final String target;
  final String? targetHint;
  final String status;
  final Color statusColor;
  final bool running;

  /// Stable identity shared by workflow and result, independent of the label.
  final String toolName;

  /// Null when the action does not disclose more content.
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final text = Text(target,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: context.uiType(13, weight: FontWeight.w500));
    return Row(children: [
      ActionMark(glyph: toolActionGlyph(toolName), running: running),
      SizedBox(width: gap.xs),
      Expanded(
          child: Wrap(
        spacing: gap.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (action.isNotEmpty && action != target)
            Text(action, style: context.uiType(13, color: spec.secondaryText)),
          if (target.isNotEmpty)
            targetHint == null
                ? text
                : Tooltip(message: targetHint!, child: text),
        ],
      )),
      SizedBox(width: gap.xs),
      ToolStatusBadge(
          label: status,
          statusColor: statusColor,
          icon: toolStatusIconFor(context, statusColor),
          isRunning: running),
      if (expanded != null) ...[
        SizedBox(width: gap.xxs),
        AnimatedRotation(
          turns: expanded! ? .5 : 0,
          duration: context.motionDuration(spec.core.motion.quick),
          curve: spec.core.motion.easeOut,
          child: Icon(Icons.expand_more_rounded,
              size: 18, color: spec.secondaryText),
        ),
      ],
    ]);
  }
}
