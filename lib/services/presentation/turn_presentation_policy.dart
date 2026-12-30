import '../../models/chat/assistant_turn_block.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat/turn_presentation.dart';
import '../../models/chat_message.dart';
import '../../models/skill/skill_read_receipt.dart';
import '../../models/tool/tool_result.dart';
import '../tool_ui_renderer_registry.dart';

/// A timeline section contains either one visible block or a contiguous process.
typedef TurnSection = ({AssistantTurnBlock? block, TurnProcess? process});

/// Groups intermediate work without changing the transcript. Ordinary text
/// stays visible even if a backend does not supply a terminal-answer marker.
class TurnPresentationPolicy {
  const TurnPresentationPolicy(this.registry);

  final ToolUiRendererRegistry registry;

  List<TurnSection> organize({
    required List<AssistantTurnBlock> blocks,
    required bool active,
    required ChatMessage? Function(AssistantTurnBlock) sourceFor,
  }) {
    final sections = <TurnSection>[];
    final pending = <AssistantTurnBlock>[];
    final terminal = blocks.any((b) => b.payload?['isFinalAnswer'] == true);
    // A lone, unfinished reasoning stream may be the only visible content
    // during handoff from the runtime preview to the persisted turn.
    final onlyReasoning = blocks.every((b) =>
        (b.text ?? '').trim().isEmpty && (b.reasoningText ?? '').isNotEmpty);
    final previewing = !terminal &&
        (active ||
            onlyReasoning ||
            blocks.any((b) =>
                b.payload?['isRuntimePreview'] == true ||
                sourceFor(b)?.status == MessageStatus.generating));

    void flush() {
      if (pending.isEmpty) return;
      sections.add((
        block: null,
        process: TurnProcess(
          blocks: List.unmodifiable(pending),
          previewing: previewing,
        )
      ));
      pending.clear();
    }

    String? preparingTurn;
    for (final block in blocks) {
      final source = sourceFor(block);
      if (_isProcess(block, source, preparing: preparingTurn == block.turnId)) {
        // A guide can be followed by reasoning and a text preamble before
        // a tool starts. Scope this to one preparation, never to the answer
        // after the subsequent action or to another conversation turn.
        if (block.toolResult case final result?) {
          preparingTurn = registry.findResultRenderer(result.toolName)
                  is ToolPreparationRenderer
              ? block.turnId
              : null;
        } else if (block.type == AssistantTurnBlockType.toolWorkflow) {
          preparingTurn = null;
        }
        pending.add(block);
        continue;
      }
      preparingTurn = null;
      // Some providers deliver reasoning and the answer in the same message.
      // Split only its display; the original block and answer identity survive.
      final split = (block.type == AssistantTurnBlockType.finalResponse ||
              block.type == AssistantTurnBlockType.analysis) &&
          (block.reasoningText?.trim().isNotEmpty ?? false);
      if (split) {
        pending.add(
            block.copyWith(type: AssistantTurnBlockType.analysis, text: ''));
      }
      flush();
      sections.add((
        block: split ? block.copyWith(reasoningText: '') : block,
        process: null
      ));
    }
    flush();
    return sections;
  }

  bool _isProcess(AssistantTurnBlock block, ChatMessage? source,
      {required bool preparing}) {
    if (source?.attachments.isNotEmpty == true ||
        source?.status == MessageStatus.failed ||
        source?.status == MessageStatus.interrupted ||
        block.payload?['isFinalAnswer'] == true) {
      return false;
    }
    switch (block.type) {
      case AssistantTurnBlockType.analysis:
      case AssistantTurnBlockType.finalResponse:
        return block.payload?['isTerminal'] == false ||
            (preparing &&
                block.payload?['isRuntimePreview'] == true &&
                block.payload?['isTerminal'] != true) ||
            ((block.text ?? '').trim().isEmpty &&
                (block.reasoningText ?? '').trim().isNotEmpty);
      case AssistantTurnBlockType.toolWorkflow:
        final steps = block.workflowSteps;
        if (steps == null || steps.isEmpty) return false;
        return steps.every((step) =>
            step.toolName != 'ask_user_question' &&
            (step.status == ToolWorkflowStepStatus.completed ||
                (!step.showsConfirmationActions &&
                    (step.status == ToolWorkflowStepStatus.proposed ||
                        step.status == ToolWorkflowStepStatus.running))) &&
            registry.findWorkflowRenderer(step.toolName)
                is! ToolDeliveryRenderer);
      case AssistantTurnBlockType.toolResultSummary:
        final result = block.toolResult;
        return result != null &&
            result.status == ToolExecutionStatus.success &&
            !result.isOutcomeTool &&
            SkillReadReceipt.fromResult(result) == null &&
            registry.findResultRenderer(result.toolName)
                is! ToolDeliveryRenderer;
      case AssistantTurnBlockType.structuredOutput:
      case AssistantTurnBlockType.artifact:
        return false;
    }
  }
}
