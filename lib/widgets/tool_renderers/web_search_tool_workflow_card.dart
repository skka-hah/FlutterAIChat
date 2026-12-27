import 'package:flutter/material.dart';

import '../../models/chat/tool_phase_visibility.dart';
import '../../models/chat/tool_presentation_event.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../tools/core/tool_display_names.dart';
import 'research_tool_card_shell.dart';
import 'web_search_tool_result_card.dart';

class WebSearchToolWorkflowCard extends StatelessWidget {
  const WebSearchToolWorkflowCard({
    super.key,
    required this.steps,
    this.onTap,
  });

  final List<ToolWorkflowStep> steps;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final step = steps.isEmpty ? null : steps.last;
    final details = step?.details ?? const <String, dynamic>{};
    final queries = details['queries'];
    final query = queries is List
        ? queries.whereType<String>().map((q) => q.trim()).toSet().join(' · ')
        : (details['query'] ?? '').toString().trim();
    final toolName = step?.toolName.trim() ?? 'web_search';
    final images = toolName == 'image_search';

    return ResearchToolCardShell(
      toolName: toolName,
      actionLabel: resolveToolDisplayName(toolName),
      primaryText: query.isNotEmpty
          ? query
          : step?.status == ToolWorkflowStepStatus.running
              ? '搜索中'
              : '搜索',
      statusLabel: images && step?.status == ToolWorkflowStepStatus.completed
          ? imageSearchResultLabel(details['images'])
          : workflowStatusLabel(step),
      statusColor: workflowStatusColor(context, step),
      isRunning: step?.status == ToolWorkflowStepStatus.running,
      onTap: images ? null : onTap,
    );
  }
}

class WebSearchToolUiRenderer extends ToolUiRenderer {
  const WebSearchToolUiRenderer();

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    return WebSearchToolResultCard(result: result);
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return WebSearchToolWorkflowCard(
      steps: steps,
      onTap: onTap,
    );
  }

  @override
  bool supportsResult(String toolName) =>
      const {'web_search', 'image_search'}.contains(toolName.trim());

  @override
  bool supportsWorkflowStep(String toolName) => supportsResult(toolName);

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
}
