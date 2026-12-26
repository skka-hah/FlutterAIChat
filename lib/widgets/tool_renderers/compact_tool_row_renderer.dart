import 'package:flutter/material.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_theme_spec.dart';
import '../../services/workspace/workspace_id_generator.dart';
import '../../theme/app_spacing.dart';
import 'tool_activity_line.dart';

typedef CompactToolRowWorkflowMapper = CompactToolRowModel Function(
    List<ToolWorkflowStep> steps);
typedef CompactToolRowResultMapper = CompactToolRowModel Function(
  ToolResult result,
);

/// 紧凑工具行的语义状态。
///
/// 这里只保留"成功 / 警告 / 进行中"三档语义，颜色在 `CompactToolRow.build`
/// 时再通过当前 `AppThemeSpec` 解析，确保主题切换后所有 Compact 卡片
/// （Read / LS / Grep / Glob / guideline 等）的状态色都跟随主题。
enum CompactToolRowStatus {
  running,
  success,
  warning,
}

class CompactToolRowModel {
  const CompactToolRowModel({
    required this.actionLabel,
    required this.primaryText,
    required this.statusLabel,
    required this.status,
    this.isRunning = false,
  });

  /// Low-noise verb that tells the user what kind of tool action happened.
  final String actionLabel;

  /// Core target text shown after the action label.
  final String primaryText;

  /// Compact state label shown on the right side of the row.
  final String statusLabel;

  /// 语义状态，由 widget 在 build 时映射到主题状态色 token。
  final CompactToolRowStatus status;

  /// Whether the row represents a running workflow item.
  final bool isRunning;
}

/// 把语义状态映射到当前主题的状态色 token。
Color compactToolRowStatusColor(
  BuildContext context,
  CompactToolRowStatus status,
) {
  final colors = Theme.of(context).extension<AppThemeSpec>()!;
  switch (status) {
    case CompactToolRowStatus.running:
      return colors.workflowRunning;
    case CompactToolRowStatus.success:
      return colors.workflowSuccess;
    case CompactToolRowStatus.warning:
      return colors.workflowWarning;
  }
}

class CompactToolRow extends StatelessWidget {
  const CompactToolRow({
    super.key,
    required this.model,
  });

  final CompactToolRowModel model;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    const root = '/workspaces/${WorkspaceIdGenerator.defaultWorkspaceId}/';
    final path = model.primaryText;
    final relative = path.startsWith(root) && path.length > root.length;
    return Padding(
      padding:
          EdgeInsets.symmetric(horizontal: spacing.sm, vertical: spacing.xs),
      child: ToolActivityLine(
        action: model.actionLabel,
        target: relative ? path.substring(root.length) : path,
        targetHint: relative ? path : null,
        icon: relative ? Icons.description_outlined : Icons.terminal_rounded,
        status: model.statusLabel,
        statusColor: compactToolRowStatusColor(context, model.status),
        running: model.isRunning,
      ),
    );
  }
}

class CompactToolRowToolUiRenderer extends ToolUiRenderer {
  const CompactToolRowToolUiRenderer({
    required this.toolName,
    required this.workflowMapper,
    required this.resultMapper,
  });

  final String toolName;
  final CompactToolRowWorkflowMapper workflowMapper;
  final CompactToolRowResultMapper resultMapper;

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    return CompactToolRow(model: resultMapper(result));
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return CompactToolRow(model: workflowMapper(steps));
  }

  @override
  bool supportsResult(String toolName) => toolName.trim() == this.toolName;

  @override
  bool supportsWorkflowStep(String toolName) =>
      toolName.trim() == this.toolName;
}
