import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/tool_phase_visibility.dart';
import 'package:ai_chat/models/chat/tool_presentation_event.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/tool_ui_renderer_registry.dart';

/// Projects standardized tool presentation events into timeline blocks.
///
/// This keeps tool workflow/result block construction on the presentation side
/// of the boundary instead of rebuilding those blocks directly from messages.
class ToolPresentationBlockProjector {
  const ToolPresentationBlockProjector({
    this.registry = const ToolUiRendererRegistry(),
  });

  final ToolUiRendererRegistry registry;

  List<AssistantTurnBlock> project({
    required List<ToolPresentationEvent> events,

    /// Stop unfinished steps in closed turns while preserving real results.
    Set<String> interruptedTurns = const {},
  }) {
    if (events.isEmpty) {
      return const <AssistantTurnBlock>[];
    }

    final sortedEvents = [...events]..sort((left, right) {
        final turnOrder = left.turnId.compareTo(right.turnId);
        if (turnOrder != 0) {
          return turnOrder;
        }
        final timeOrder = left.timestamp.compareTo(right.timestamp);
        if (timeOrder != 0) {
          return timeOrder;
        }
        return (left.sourceMessageId ?? 0)
            .compareTo(right.sourceMessageId ?? 0);
      });

    final blocks = <AssistantTurnBlock>[];
    final sequenceByTurn = <String, int>{};
    // Each block starts as one call. Its phases can be interleaved with
    // unrelated calls, even when the same tool runs several times.
    final positions = <(String, String, String), int>{};

    for (final event in sortedEvents) {
      // Dedicated delivery surfaces may hide successful result cards. A
      // missing or failed output still needs a visible terminal status.
      final unsuccessful = event.phase == ToolPresentationEventPhase.result &&
          event.data['status'] != ToolExecutionStatus.success.name;
      if (!unsuccessful &&
          registry.visibilityForPhase(event.toolName, event.phase) ==
              ToolPhaseVisibility.hidden) {
        continue;
      }
      final nextSequence = (sequenceByTurn[event.turnId] ?? 0) + 1;
      sequenceByTurn[event.turnId] = nextSequence;
      final block = switch (event.phase) {
        ToolPresentationEventPhase.result => _buildResultBlock(
            event: event,
            sequence: nextSequence,
          ),
        ToolPresentationEventPhase.proposed ||
        ToolPresentationEventPhase.awaitingConfirmation ||
        ToolPresentationEventPhase.running =>
          _buildWorkflowBlock(
            interrupted: interruptedTurns.contains(event.turnId),
            event: event,
            sequence: nextSequence,
          ),
      };
      if (event.standaloneId != null) {
        blocks.add(block);
        continue;
      }
      final hasIdentity = (event.providerCallId?.trim().isNotEmpty ?? false) ||
          (event.stepId?.trim().isNotEmpty ?? false);
      final key = (event.turnId, event.toolName, block.logicalId!);
      final position =
          hasIdentity ? positions[key] : _unidentifiedWorkflow(blocks, block);
      if (position == null) {
        if (hasIdentity) positions[key] = blocks.length;
        blocks.add(block);
        continue;
      }
      final prior = blocks[position];
      // A late progress update cannot restart a completed call.
      if (prior.toolResult != null) continue;
      blocks[position] = block.copyWith(
        id: block.toolResult == null ? prior.id : block.id,
        sequence: prior.sequence,
        createdAt: prior.createdAt,
        payload: {
          ...?block.payload,
          'sourceMessageId': block.payload?['sourceMessageId'] ??
              prior.payload?['sourceMessageId'],
        },
      );
    }

    return blocks;
  }

  AssistantTurnBlock _buildWorkflowBlock({
    required bool interrupted,
    required ToolPresentationEvent event,
    required int sequence,
  }) {
    final step = ToolWorkflowStep(
      stepId: event.stepId ?? '${event.turnId}-step-$sequence',
      turnId: event.turnId,
      toolName: event.toolName,
      title: (event.data['summary'] ?? '').toString(),
      summary: (event.data['summary'] ?? '').toString(),
      status: interrupted
          ? ToolWorkflowStepStatus.cancelled
          : _stepStatusForPhase(event.phase),
      requiresConfirmation: event.data['requiresConfirmation'] == true,
      executionPolicy: event.data['executionPolicy'] as String?,
      toolAccess: event.data['toolAccess'] is Map
          ? Map<String, dynamic>.from(event.data['toolAccess'] as Map)
          : null,
      details: event.data['arguments'] is Map
          ? Map<String, dynamic>.from(event.data['arguments'] as Map)
          : const <String, dynamic>{},
    );

    return AssistantTurnBlock(
      id: '${event.turnId}-workflow-$sequence',
      turnId: event.turnId,
      type: AssistantTurnBlockType.toolWorkflow,
      sequence: sequence,
      createdAt: event.timestamp,
      updatedAt: event.timestamp,
      logicalId: _toolLogicalId(
        providerCallId: event.providerCallId,
        turnId: event.turnId,
        stepId: event.stepId,
      ),
      status: step.status.name,
      title: step.title,
      text: step.summary,
      payload: {
        if (event.sourceMessageId != null)
          'sourceMessageId': event.sourceMessageId,
        'steps': [
          {
            ..._stepToJson(step),
            if (event.providerCallId != null)
              'providerCallId': event.providerCallId,
          },
        ],
      },
      workflowSteps: [step],
    );
  }

  AssistantTurnBlock _buildResultBlock({
    required ToolPresentationEvent event,
    required int sequence,
  }) {
    final result = _toolResultFromEvent(event);
    return AssistantTurnBlock(
      id: '${event.turnId}-tool-result-$sequence',
      turnId: event.turnId,
      type: AssistantTurnBlockType.toolResultSummary,
      sequence: sequence,
      createdAt: event.timestamp,
      updatedAt: event.timestamp,
      logicalId: event.standaloneId ??
          _toolLogicalId(
            providerCallId: event.providerCallId,
            turnId: event.turnId,
            stepId: event.stepId,
          ),
      status: result.status.name,
      title: result.toolName,
      text: result.summary,
      payload: {
        if (event.sourceMessageId != null)
          'sourceMessageId': event.sourceMessageId,
        ...result.toJson(),
        if (event.providerCallId != null)
          'providerCallId': event.providerCallId,
        if (event.stepId != null) 'stepId': event.stepId,
      },
      toolResult: result,
    );
  }

  /// Shared cross-source identity for one logical tool invocation.
  ///
  /// Prefers the provider-issued call id so preview tool_use blocks and
  /// persisted toolInvocation/toolResult blocks dedup on the exact same value;
  /// falls back to `<turnId>:<stepId>` when the provider stream omitted an id.
  static String _toolLogicalId({
    required String? providerCallId,
    required String turnId,
    required String? stepId,
  }) {
    final trimmedCallId = (providerCallId ?? '').trim();
    if (trimmedCallId.isNotEmpty) {
      return 'tool:$trimmedCallId';
    }
    final trimmedStepId = (stepId ?? '').trim();
    if (trimmedStepId.isNotEmpty) {
      return 'tool:$turnId:$trimmedStepId';
    }
    return 'tool:$turnId';
  }

  // A result with no call or ledger id may only close an unambiguous step.
  // Matching by name alone when several calls run risks hiding real failures.
  int? _unidentifiedWorkflow(
    List<AssistantTurnBlock> blocks,
    AssistantTurnBlock block,
  ) {
    final result = block.toolResult;
    if (result == null) return null;
    final data = result.data;
    final resource =
        _firstNonEmptyString([data['resourceId'], data['artifactId']]);
    final path = _firstNonEmptyString(
        [data['filePath'], data['sourcePath'], data['path']]);
    int? match;
    for (var i = blocks.length - 1; i >= 0; i--) {
      final candidate = blocks[i];
      if (candidate.turnId != block.turnId) break;
      final step = candidate.workflowSteps?.single;
      if (step == null || step.toolName != result.toolName) continue;
      final details = step.details;
      if (resource != null) {
        if (_firstNonEmptyString([
              details['resourceId'],
              details['artifactId'],
              details['id']
            ]) !=
            resource) {
          continue;
        }
      } else if (path != null &&
          _firstNonEmptyString([
                details['file_path'],
                details['filePath'],
                details['sourcePath'],
                details['path']
              ]) !=
              path) {
        continue;
      }
      if (match != null) return null;
      match = i;
    }
    return match;
  }

  String? _firstNonEmptyString(List<Object?> values) {
    for (final value in values) {
      final trimmed = (value ?? '').toString().trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return null;
  }

  ToolWorkflowStepStatus _stepStatusForPhase(ToolPresentationEventPhase phase) {
    switch (phase) {
      case ToolPresentationEventPhase.proposed:
        return ToolWorkflowStepStatus.proposed;
      case ToolPresentationEventPhase.awaitingConfirmation:
        return ToolWorkflowStepStatus.awaitingConfirmation;
      case ToolPresentationEventPhase.running:
        return ToolWorkflowStepStatus.running;
      case ToolPresentationEventPhase.result:
        return ToolWorkflowStepStatus.completed;
    }
  }

  Map<String, dynamic> _stepToJson(ToolWorkflowStep step) {
    return {
      'stepId': step.stepId,
      'turnId': step.turnId,
      'toolName': step.toolName,
      'title': step.title,
      'summary': step.summary,
      'status': step.status.name,
      'requiresConfirmation': step.requiresConfirmation,
      if (step.resolvedExecutionPolicy != null)
        'executionPolicy': step.resolvedExecutionPolicy,
      if (step.toolAccess != null) 'toolAccess': step.toolAccess,
      'details': step.details,
    };
  }

  ToolResult _toolResultFromEvent(ToolPresentationEvent event) {
    return ToolResult.fromJson({
      'toolName': event.toolName,
      'status': event.data['status'] ?? 'failure',
      if (event.providerCallId != null) 'providerCallId': event.providerCallId,
      'summary': event.data['summary'] ?? '',
      'data': event.data['data'] ?? const <String, dynamic>{},
      if (event.data['executionPolicy'] != null)
        'executionPolicy': event.data['executionPolicy'],
      if (event.data['toolAccess'] != null)
        'toolAccess': event.data['toolAccess'],
      if (event.data['errorMessage'] != null)
        'errorMessage': event.data['errorMessage'],
    });
  }
}
