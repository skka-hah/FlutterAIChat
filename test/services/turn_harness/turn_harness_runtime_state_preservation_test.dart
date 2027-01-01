import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:ai_chat/services/skills/skill_invocation_guard.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:flutter_test/flutter_test.dart';

import 'turn_harness_test_support.dart';

void main() {
  test(
      'TurnHarness preserves host-owned runtime_context keys when merging decision.providerState',
      () async {
    final eventRepository = InMemoryChatEventRepository();
    final turnRepository = InMemoryChatTurnRepository();
    const continuedSkill = {
      'skillId': 'pdf-review',
      'name': 'PDF Review',
      'directoryPath': '/skills/pdf-review',
      'markdown': '# PDF Review\nInspect tables.',
    };
    final turnId = await turnRepository.createTurn(
      ChatTurn(
        id: 71,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: 'Summarize the workspace changes',
        providerStateJson: const {
          SessionRuntimeMarkerService.runtimeContextKey: {
            'trace_turn_id': 'trace_71',
            'workspace_id': 'ws_alpha',
            SessionRuntimeMarkerService.workspaceChangeReminderKey:
                'Workspace switched to ws_alpha',
            SkillInvocationGuard.continuationKey: [continuedSkill],
          },
        },
      ),
    );
    final turn = (await turnRepository.getTurn(turnId))!;
    final plannerService = RecordingDecisionPlannerService([
      const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: 'Done summarizing.',
        diagnosticCode: 'planner_action_respond',
        providerState: {
          'response_id': 'resp_71',
          // Provider payloads must never overwrite host runtime_context.
          SessionRuntimeMarkerService.runtimeContextKey: {
            'trace_turn_id': 'spoofed',
            'workspace_id': 'ws_spoofed',
          },
        },
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: true,
      ),
    ]);

    final harness = TurnHarness(
      plannerService: plannerService,
      turnRepository: turnRepository,
      eventRepository: eventRepository,
      transcriptBuilderService: TranscriptBuilderService(
        eventRepository: eventRepository,
      ),
      turnVerifier: AlwaysStopVerifier(),
      toolCallService: FakeToolCallService(
        executeResult: const ToolPreparationResult.noTool(),
      ),
      limits: const AgentLoopLimits(maxIterations: 2),
      chatStorage: NoopChatStorage(),
    );

    await harness
        .runTurn(turn: turn, config: ChatConfig(systemPrompt: ''))
        .drain<void>();

    final persisted = (await turnRepository.getTurn(turnId))!;
    expect(persisted.providerStateJson?['response_id'], 'resp_71');
    final runtimeContext = persisted
        .providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey]
        as Map<String, dynamic>?;
    expect(runtimeContext, isNotNull);
    expect(runtimeContext!['trace_turn_id'], 'trace_71');
    expect(runtimeContext['workspace_id'], 'ws_alpha');
    expect(
      runtimeContext[SessionRuntimeMarkerService.workspaceChangeReminderKey],
      'Workspace switched to ws_alpha',
    );
    expect(
      runtimeContext[SkillInvocationGuard.continuationKey],
      [continuedSkill],
    );
  });
}
