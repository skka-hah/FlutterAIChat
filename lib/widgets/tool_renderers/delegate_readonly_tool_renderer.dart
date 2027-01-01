import 'package:flutter/material.dart';

import '../../models/agent/read_only_subagent.dart';
import '../../models/chat/tool_phase_visibility.dart';
import '../../models/chat/tool_presentation_event.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/handlers/delegate_readonly_tool_handler.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_surface.dart';
import 'research_tool_card_shell.dart';

/// Custom tool renderer for `delegate_readonly` workflow steps and receipts.
class DelegateReadonlyToolUiRenderer extends ToolUiRenderer {
  const DelegateReadonlyToolUiRenderer();

  @override
  bool supportsWorkflowStep(String toolName) =>
      toolName.trim() == DelegateReadonlyToolHandler.name;

  @override
  bool supportsResult(String toolName) =>
      toolName.trim() == DelegateReadonlyToolHandler.name;

  @override
  ToolPhaseVisibility visibilityForPhase(
    String toolName,
    ToolPresentationEventPhase phase,
  ) {
    if (supportsWorkflowStep(toolName) &&
        phase == ToolPresentationEventPhase.proposed) {
      return ToolPhaseVisibility.hidden;
    }
    return ToolPhaseVisibility.visible;
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    final step = steps.isEmpty ? null : steps.last;
    final details = step?.details ?? const <String, dynamic>{};
    final rawTasks = details['tasks'];
    final taskMaps = rawTasks is List
        ? rawTasks.whereType<Map>().toList(growable: false)
        : const <Map>[];
    final primaryText = _buildWorkflowPrimaryText(
      taskMaps: taskMaps,
      running: step?.status == ToolWorkflowStepStatus.running,
    );

    return ResearchToolCardShell(
      toolName: DelegateReadonlyToolHandler.name,
      actionLabel: '委派子任务',
      primaryText: primaryText,
      statusLabel: workflowStatusLabel(step),
      statusColor: workflowStatusColor(context, step),
      isRunning: step?.status == ToolWorkflowStepStatus.running,
      onTap: onTap,
    );
  }

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    final subagents = _normalizeSubagents(result.data['subagents']);
    final completed = subagents.where((item) => item['status'] == 'completed').length;
    final total = subagents.length;
    final partial = result.status == ToolExecutionStatus.success &&
        total > 0 &&
        completed < total;
    final sourceTotal = _countSources(subagents);
    final primaryText = _buildResultPrimaryText(
      completed: completed,
      total: total,
      sourceTotal: sourceTotal,
      fallback: result.summary,
    );

    return ResearchToolCardShell(
      toolName: DelegateReadonlyToolHandler.name,
      actionLabel: '委派子任务',
      primaryText: primaryText,
      statusLabel: partial ? '部分完成' : result.statusLabel,
      statusColor: partial
          ? context.appThemeSpec.workflowWarning
          : resultStatusColor(context, result),
      compactSuccess: !partial && result.status == ToolExecutionStatus.success,
      detailHint: subagents.isEmpty ? null : '查看子任务详情',
      onTap: subagents.isEmpty
          ? null
          : () => _showSubagentDetails(context, subagents),
    );
  }

  static List<Map<String, dynamic>> _normalizeSubagents(Object? raw) {
    if (raw is! List) return const <Map<String, dynamic>>[];
    return raw.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  static int _countSources(List<Map<String, dynamic>> subagents) {
    var count = 0;
    for (final item in subagents) {
      if (item['sources'] case final List files) count += files.length;
      if (item['webSources'] case final List pages) count += pages.length;
    }
    return count;
  }

  static String _buildWorkflowPrimaryText({
    required List<Map> taskMaps,
    required bool running,
  }) {
    if (taskMaps.isEmpty) {
      return running ? '并行查证中' : '只读子任务';
    }
    final profiles = {
      for (final task in taskMaps)
        _profileLabel(ReadOnlySubagentProfile.tryParse(task['profile']) ??
            ReadOnlySubagentProfile.workspaceFiles),
    }.join(' / ');
    return '${taskMaps.length} 项子任务 · $profiles';
  }

  static String _buildResultPrimaryText({
    required int completed,
    required int total,
    required int sourceTotal,
    required String fallback,
  }) {
    if (total <= 0) {
      return fallback.trim().isEmpty ? '子任务回执' : fallback.trim();
    }
    final base = '完成 $completed/$total';
    if (sourceTotal <= 0) return base;
    return '$base · $sourceTotal 份来源';
  }

  static String _profileLabel(ReadOnlySubagentProfile profile) =>
      switch (profile) {
        ReadOnlySubagentProfile.workspaceFiles => '文件查证',
        ReadOnlySubagentProfile.workspaceExplore => '工作区探索',
        ReadOnlySubagentProfile.webResearch => '网页调研',
      };

  static String _statusLabel(String status) => switch (status) {
        'completed' => '已完成',
        'failed' => '失败',
        'timed_out' => '超时',
        'cancelled' => '已取消',
        'not_started' => '未启动',
        _ => status,
      };

  static AppBadgeTone _statusTone(String status) => switch (status) {
        'completed' => AppBadgeTone.success,
        'timed_out' || 'cancelled' || 'not_started' || 'failed' =>
          AppBadgeTone.warning,
        _ => AppBadgeTone.neutral,
      };

  static Future<void> _showSubagentDetails(
    BuildContext context,
    List<Map<String, dynamic>> subagents,
  ) async {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final theme = context.appThemeSpec;
    final completed =
        subagents.where((item) => item['status'] == 'completed').length;

    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '子任务查证详情',
      subtitle: '完成 $completed/${subagents.length}',
      bodyPadding: EdgeInsets.fromLTRB(
        spacing.lg,
        spacing.xxs,
        spacing.lg,
        spacing.lg,
      ),
      body: ListView.separated(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: subagents.length,
        separatorBuilder: (_, __) => SizedBox(height: spacing.sm),
        itemBuilder: (context, index) {
          final item = subagents[index];
          final status = (item['status'] ?? 'failed').toString();
          final profile = ReadOnlySubagentProfile.tryParse(item['profile']) ??
              ReadOnlySubagentProfile.workspaceFiles;
          final goal = (item['goal'] ?? '').toString().trim();
          final answer = (item['answer'] ?? '').toString().trim();
          final fileCount =
              item['sources'] is List ? (item['sources'] as List).length : 0;
          final webCount = item['webSources'] is List
              ? (item['webSources'] as List).length
              : 0;
          final usedSideModel = item['usedSideModel'] == true;
          final metaParts = <String>[
            _profileLabel(profile),
            if (fileCount > 0) '$fileCount 个文件',
            if (webCount > 0) '$webCount 个网页',
            if (usedSideModel) '辅助模型',
          ];

          return AppSurface(
            role: AppSurfaceRole.figure,
            padding: EdgeInsets.all(spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        goal.isEmpty ? '子任务 ${index + 1}' : goal,
                        style: context.uiText(
                          AppTextRole.body,
                          color: theme.primaryText,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    SizedBox(width: spacing.sm),
                    AppBadge(
                      label: _statusLabel(status),
                      tone: _statusTone(status),
                    ),
                  ],
                ),
                SizedBox(height: spacing.xxs),
                Text(
                  metaParts.join(' · '),
                  style: context.uiText(
                    AppTextRole.caption,
                    color: theme.secondaryText,
                  ),
                ),
                if (answer.isNotEmpty) ...[
                  SizedBox(height: spacing.xs),
                  Text(
                    answer,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiText(
                      AppTextRole.caption,
                      color: theme.primaryText,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
