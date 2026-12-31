import 'package:flutter/material.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/tool/tool_result.dart';
import '../../theme/app_theme_spec.dart';
import '../../theme/app_radius.dart';
import '../../theme/app_spacing.dart';
import '../animations/action_mark.dart';
import 'tool_status_badge.dart';
import 'tool_activity_line.dart';
import '../../theme/app_control_style.dart';
import '../shared/app_pressable.dart';

class ResearchToolCardShell extends StatelessWidget {
  const ResearchToolCardShell({
    super.key,
    required this.toolName,
    required this.actionLabel,
    required this.primaryText,
    required this.statusLabel,
    required this.statusColor,
    this.isRunning = false,
    this.body,
    this.detailHint,
    this.compactSuccess = false,
    this.expanded = false,
    this.onTap,
    this.expandedChild,
  });

  final String actionLabel;
  final String primaryText;
  final String statusLabel;
  final Color statusColor;
  final bool isRunning;
  final Widget? body;

  /// A sheet opens from the entire row. This names the action for assistive
  /// technology and pointer users without adding a second line of instructions.
  final String? detailHint;

  /// Suppress the redundant completion caption for successful page lookups.
  final bool compactSuccess;
  final bool expanded;
  final VoidCallback? onTap;
  final Widget? expandedChild;

  /// Identifies the tool family without repeating the title.
  final String toolName;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final hasExpandedChild = expandedChild != null;

    final motion = colors.core.motion;
    final row = AppPressable(
      borderRadius: BorderRadius.circular(radius.md),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        constraints: onTap == null ? null : const BoxConstraints(minHeight: 44),
        padding: EdgeInsets.symmetric(
          horizontal: spacing.sm,
          vertical: spacing.xs,
        ),
        child: AnimatedSize(
          duration: context.motionDuration(motion.quick),
          curve: motion.easeOut,
          alignment: Alignment.topLeft,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ToolActivityLine(
                opensDetails: detailHint != null && onTap != null,
                compactSuccess: compactSuccess,
                action: actionLabel,
                target: primaryText,
                status: statusLabel,
                statusColor: statusColor,
                running: isRunning,
                expanded: hasExpandedChild ? expanded : null,
                toolName: toolName,
              ),
              if (expanded && expandedChild != null) ...[
                if (body != null) ...[
                  SizedBox(height: spacing.sm),
                  body!,
                ],
                SizedBox(height: spacing.sm),
                const Divider(height: 1),
                SizedBox(height: spacing.sm),
                expandedChild!,
              ] else if (body != null) ...[
                SizedBox(height: spacing.sm),
                body!,
              ],
            ],
          ),
        ),
      ),
    );
    if (onTap == null) return row;
    return Semantics(
      button: true,
      expanded: hasExpandedChild ? expanded : null,
      child:
          detailHint == null ? row : Tooltip(message: detailHint!, child: row),
    );
  }
}

class ResearchWorkflowItem extends StatelessWidget {
  const ResearchWorkflowItem({
    super.key,
    required this.title,
    required this.statusLabel,
    required this.statusColor,
    this.isRunning = false,
    this.subtitle,
  });

  final String title;
  final String statusLabel;
  final Color statusColor;
  final bool isRunning;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: spacing.sm,
        vertical: spacing.xs,
      ),
      decoration: BoxDecoration(
        color: colors.chatBackground.withValues(alpha: 0.34),
        borderRadius: BorderRadius.circular(radius.sm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ActionMark(glyph: ActionGlyph.process, running: isRunning),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.uiType(13, weight: FontWeight.w600),
                ),
                if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                  SizedBox(height: spacing.xxs),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiType(13, color: colors.secondaryText),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(width: spacing.sm),
          ToolStatusBadge(
            label: statusLabel,
            statusColor: statusColor,
            icon: toolStatusIconFor(context, statusColor),
            isRunning: isRunning,
          ),
        ],
      ),
    );
  }
}

String workflowStatusLabel(ToolWorkflowStep? step) {
  switch (step?.status) {
    case ToolWorkflowStepStatus.awaitingConfirmation:
      return '待确认';
    case ToolWorkflowStepStatus.running:
      return '执行中';
    case ToolWorkflowStepStatus.completed:
      return '完成';
    case ToolWorkflowStepStatus.failed:
      return '失败';
    case ToolWorkflowStepStatus.cancelled:
      return '已取消';
    case ToolWorkflowStepStatus.proposed:
    case null:
      return '已提议';
  }
}

String aggregateWorkflowStatusLabel(List<ToolWorkflowStep> steps) {
  if (steps.isEmpty) {
    return workflowStatusLabel(null);
  }
  final running = steps
      .where((step) => step.status == ToolWorkflowStepStatus.running)
      .length;
  if (running > 1) {
    return '$running 个执行中';
  }
  final awaiting = steps
      .where(
        (step) => step.status == ToolWorkflowStepStatus.awaitingConfirmation,
      )
      .length;
  if (awaiting > 1) {
    return '$awaiting 个待确认';
  }
  final failed = steps
      .where((step) => step.status == ToolWorkflowStepStatus.failed)
      .length;
  final completed = steps
      .where((step) => step.status == ToolWorkflowStepStatus.completed)
      .length;
  if (failed > 0 && completed > 0) {
    return '部分失败';
  }
  if (completed == steps.length && steps.length > 1) {
    return '全部完成';
  }
  return workflowStatusLabel(steps.last);
}

Color workflowStatusColor(BuildContext context, ToolWorkflowStep? step) {
  final colors = Theme.of(context).extension<AppThemeSpec>()!;
  switch (step?.status) {
    case ToolWorkflowStepStatus.completed:
      return colors.workflowSuccess;
    case ToolWorkflowStepStatus.failed:
    case ToolWorkflowStepStatus.cancelled:
      return colors.workflowWarning;
    case ToolWorkflowStepStatus.awaitingConfirmation:
    case ToolWorkflowStepStatus.running:
    case ToolWorkflowStepStatus.proposed:
    case null:
      return colors.workflowRunning;
  }
}

Color aggregateWorkflowStatusColor(
  BuildContext context,
  List<ToolWorkflowStep> steps,
) {
  if (steps.isEmpty) {
    return workflowStatusColor(context, null);
  }
  final hasRunning = steps.any(
    (step) => step.status == ToolWorkflowStepStatus.running,
  );
  if (hasRunning) {
    return workflowStatusColor(
        context,
        const ToolWorkflowStep(
          stepId: '',
          turnId: '',
          toolName: '',
          title: '',
          summary: '',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: false,
        ));
  }
  final hasAwaiting = steps.any(
    (step) => step.status == ToolWorkflowStepStatus.awaitingConfirmation,
  );
  if (hasAwaiting) {
    return workflowStatusColor(
        context,
        const ToolWorkflowStep(
          stepId: '',
          turnId: '',
          toolName: '',
          title: '',
          summary: '',
          status: ToolWorkflowStepStatus.awaitingConfirmation,
          requiresConfirmation: false,
        ));
  }
  final hasFailed = steps.any(
    (step) => step.status == ToolWorkflowStepStatus.failed,
  );
  final hasCancelled = steps.any(
    (step) => step.status == ToolWorkflowStepStatus.cancelled,
  );
  if (hasFailed || hasCancelled) {
    return workflowStatusColor(
        context,
        const ToolWorkflowStep(
          stepId: '',
          turnId: '',
          toolName: '',
          title: '',
          summary: '',
          status: ToolWorkflowStepStatus.failed,
          requiresConfirmation: false,
        ));
  }
  return workflowStatusColor(context, steps.last);
}

Color resultStatusColor(BuildContext context, ToolResult result) {
  final colors = Theme.of(context).extension<AppThemeSpec>()!;
  return result.status == ToolExecutionStatus.success
      ? colors.workflowSuccess
      : colors.workflowWarning;
}
