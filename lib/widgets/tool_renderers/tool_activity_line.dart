import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import '../shared/app_icon.dart';
import 'tool_status_badge.dart';

/// Dedicated [LucideIcons] glyphs for host-capability tools shown in compact
/// activity rows. Tools returning `null` continue using [ActionMark].
IconData? toolActivityLucideIcon(String? toolName) =>
    switch (toolName?.trim()) {
      'get_current_location' => LucideIcons.mapPin,
      'extract_image_text' => LucideIcons.scanText,
      'scan_image_code' => LucideIcons.qrCode,
      _ => null,
    };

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
    this.opensDetails = false,
    this.compactSuccess = false,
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

  /// A trailing disclosure indicator leads to a separate sheet.
  final bool opensDetails;

  /// Completion is still announced when the visual is a checkmark alone.
  final bool compactSuccess;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final text = Text(target,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: context.uiType(13, weight: FontWeight.w500));
    final verb = action.isNotEmpty && action != target
        ? Text(action, style: context.uiType(13, color: spec.secondaryText))
        : null;
    final subject =
        targetHint == null ? text : Tooltip(message: targetHint!, child: text);
    final badge = compactSuccess
        ? Icon(LucideIcons.check,
            size: 16, color: statusColor, semanticLabel: status)
        : ToolStatusBadge(
            label: status,
            statusColor: statusColor,
            icon: toolStatusIconFor(context, statusColor),
            isRunning: running);
    final lucideIcon = toolActivityLucideIcon(toolName);
    final Widget mark = lucideIcon != null
        ? AppIcon(
            lucideIcon,
            size: AppIconSize.md,
            color: running ? spec.workflowRunning : spec.secondaryText,
          )
        : ActionMark(glyph: toolActionGlyph(toolName), running: running);
    final chevron = expanded != null
        ? AnimatedRotation(
            turns: expanded! ? .5 : 0,
            duration: context.motionDuration(spec.core.motion.quick),
            curve: spec.core.motion.easeOut,
            child: Icon(LucideIcons.chevronDown,
                size: 18, color: spec.secondaryText),
          )
        : opensDetails
            ? Icon(LucideIcons.chevronRight,
                size: 18, color: spec.secondaryText)
            : null;
    return LayoutBuilder(builder: (context, constraints) {
      // In a narrow reading column give the target its own line. A long
      // status should never push the verb or a file name off the screen.
      final stacked = constraints.maxWidth <
          MediaQuery.textScalerOf(context).scale(13) * 20;
      if (stacked) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              mark,
              SizedBox(width: gap.xs),
              Expanded(
                child: Wrap(
                  spacing: gap.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [if (verb != null) verb, badge],
                ),
              ),
              if (chevron != null) chevron,
            ]),
            if (target.isNotEmpty) subject,
          ],
        );
      }
      return Row(children: [
        mark,
        SizedBox(width: gap.xs),
        Expanded(
          child: Wrap(
            spacing: gap.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (verb != null) verb,
              if (target.isNotEmpty) subject,
            ],
          ),
        ),
        SizedBox(width: gap.xs),
        badge,
        if (chevron != null) ...[SizedBox(width: gap.xxs), chevron],
      ]);
    });
  }
}
