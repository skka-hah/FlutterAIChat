import 'package:flutter/widgets.dart';

import '../../models/chat/tool_phase_visibility.dart';
import '../../models/chat/tool_presentation_event.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import 'compact_tool_row_renderer.dart';

/// Keeps the artifact guideline step visible as a minimal timeline hint
/// without surfacing model-facing contract details to the user.
class CreateArtifactGuidelineToolUiRenderer extends ToolUiRenderer
    implements ToolPreparationRenderer {
  const CreateArtifactGuidelineToolUiRenderer()
      : _toolName = 'create_visualization__guideline',
        _label = '可视化规范';

  /// Present application guidance without exposing the SDK contract in chat.
  const CreateArtifactGuidelineToolUiRenderer.application()
      : _toolName = 'create_application__guideline',
        _label = '应用规范';

  final String _toolName;
  final String _label;

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    final loaded = result.status == ToolExecutionStatus.success;
    return CompactToolRow(
      toolName: result.toolName,
      model: CompactToolRowModel(
        actionLabel: '规范',
        primaryText: loaded ? '已加载$_label' : _label,
        statusLabel: result.statusLabel,
        status: loaded
            ? CompactToolRowStatus.success
            : CompactToolRowStatus.warning,
      ),
    );
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return null;
  }

  @override
  bool supportsResult(String toolName) => toolName.trim() == _toolName;

  @override
  bool supportsWorkflowStep(String toolName) => toolName.trim() == _toolName;

  @override
  ToolPhaseVisibility visibilityForPhase(
    String toolName,
    ToolPresentationEventPhase phase,
  ) {
    if (toolName.trim() == _toolName &&
        phase != ToolPresentationEventPhase.result) {
      return ToolPhaseVisibility.hidden;
    }
    return ToolPhaseVisibility.visible;
  }
}
