import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';
import 'scenarios/ask_user_resume_scenario.dart';
import 'scenarios/create_artifact_takeover_scenario.dart';
import 'scenarios/file_ops_real_workspace_scenario.dart';
import 'scenarios/mixed_success_failure_scenario.dart';
import 'scenarios/news_multi_tool_scenario.dart';
import '../../test_utils/local_test_provider_selector.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  const style = ChatTurnProviderStyle.openaiResponses;
  final enabled = isHeadlessLiveEnabled(style);

  test(
    'responses sendMessage creates a real turn and persists user message',
    () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      await harness.sendUserMessage(
        '直接回复 OK，不要调用任何工具，也不要输出其他内容。',
      );
      final turns = await harness.listTurns();
      final messages = await harness.listMessages();
      expectAtLeastOneTurn(turns);
      expect(messages.any((message) => message.isUser), isTrue);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );

  test(
    'responses news multi-tool scenario preserves continuation state',
    () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      await harness.runScenario(buildNewsMultiToolScenario());
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(
        state,
        expectedStatus: ChatTurnStatus.completed,
      );
      expectToolCallContinuationCoverage(
        state,
        toolName: 'web_search',
        minimumDistinctCallCount: 2,
      );
      expectProviderIdsAligned(state);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );

  test(
    'responses mixed success failure scenario persists both toolResult and toolError states',
    () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      await harness.runScenario(buildMixedSuccessFailureScenario());
      final state = await harness.snapshotState();
      expectNoPlannerRequestFailure(state);
      expectTurnState(
        state,
        expectedStatus: ChatTurnStatus.completed,
      );
      expectEventTypes(
        state,
        includes: const [
          ChatEventType.toolResult,
          ChatEventType.toolError,
          ChatEventType.finalAnswer,
        ],
      );
      expectToolCallContinuationCoverage(
        state,
        toolName: 'web_search',
        minimumDistinctCallCount: 1,
      );
      expectAnyToolErrorWithProviderCallId(state, toolName: 'Read');
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );

  test(
    'responses ask-user scenario resumes the same turn after structured answers',
    () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      final autoRunResult = await harness.runScenarioWithAutoContinuation(
        buildAskUserResumeScenario(),
      );

      final waitingState = autoRunResult.firstAwaitingUserInteractionState;
      final shouldValidateStructuredAskUser =
          expectOptionalStructuredAskUserFlow(
        waitingState,
        autoRunResult.finalState,
        supportsStructuredInteraction:
            harness.providerProfile.askUserInteraction ==
                StructuredCheckpointExpectation.required,
      );
      if (!shouldValidateStructuredAskUser) {
        await harness.dispose();
        return;
      }

      expect(waitingState, isNotNull);
      expectTurnState(
        waitingState!,
        expectedStatus: ChatTurnStatus.awaitingUserInteraction,
      );
      expectEventTypes(
        waitingState,
        includesInOrder: const [
          ChatEventType.userMessage,
          ChatEventType.assistantQuestionPrompt,
        ],
      );

      final resumedState = autoRunResult.finalState;
      expectNoPlannerRequestFailure(resumedState);
      expectTurnState(
        resumedState,
        expectedStatus: ChatTurnStatus.completed,
      );
      expectEventTypes(
        resumedState,
        includesInOrder: const [
          ChatEventType.assistantQuestionPrompt,
          ChatEventType.userInteractionResult,
          ChatEventType.finalAnswer,
        ],
      );
      expectAskUserContinuationCoverage(waitingState, resumedState);
      expectCompletedAssistantAnswerPersisted(resumedState);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );

  test(
    'responses real workspace file scenario resumes after write confirmation',
    () async {
      final harness =
          await ChatSendLiveTestHarness.bootstrap(providerStyle: style);
      await harness.prepareWorkspaceFixture(
        scenarioId: 'file_ops_real_workspace',
        files: const {
          'docs/spec.md':
              '# Release Spec\n\nTODO: confirm Android rollout window.\n',
          'docs/notes.md': 'Background notes only.\n',
        },
      );

      final autoRunResult = await harness.runScenarioWithAutoContinuation(
        buildRealWorkspaceFileOpsScenario(),
      );
      final waitingState = autoRunResult.firstAwaitingToolConfirmationState;
      final shouldValidateStructuredConfirmation =
          expectOptionalStructuredToolConfirmationFlow(
        waitingState,
        autoRunResult.finalState,
        supportsStructuredInteraction:
            harness.providerProfile.toolConfirmation ==
                StructuredCheckpointExpectation.required,
      );
      if (!shouldValidateStructuredConfirmation) {
        await harness.dispose();
        return;
      }

      expect(waitingState, isNotNull);
      expectTurnState(
        waitingState!,
        expectedStatus: ChatTurnStatus.awaitingToolConfirmation,
      );
      expectEventTypes(
        waitingState,
        includes: const [
          ChatEventType.toolResult,
          ChatEventType.assistantToolConfirmation,
        ],
      );

      final resumedState = autoRunResult.finalState;
      expectNoPlannerRequestFailure(resumedState);
      expectTurnState(
        resumedState,
        expectedStatus: ChatTurnStatus.completed,
      );
      expectEventTypes(
        resumedState,
        includes: const [
          ChatEventType.assistantToolConfirmation,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.finalAnswer,
        ],
      );
      expect(harness.workspaceFileExists('artifacts/summary.md'), isTrue);
      expect(
        await harness.readWorkspaceFile('artifacts/summary.md'),
        contains('TODO'),
      );
      expectCompletedAssistantAnswerPersisted(resumedState);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );

  test(
    'responses create artifact scenario keeps truth takeover free of overlapping preview entities',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        enableArtifacts: true,
        enablePreviewProjection: true,
      );
      addTearDown(harness.dispose);
      final diagnostic = await harness.runScenarioWithTakeoverDiagnostics(
        buildCreateArtifactTakeoverScenario(),
      );
      expectNoPlannerRequestFailure(diagnostic.state);
      expectTurnState(
        diagnostic.state,
        expectedStatus: ChatTurnStatus.completed,
      );
      expectEventTypes(
        diagnostic.state,
        includes: const [
          ChatEventType.toolResult,
          ChatEventType.finalAnswer,
        ],
      );
      expectTruthTakeoverSupersedesPreview(diagnostic);
    },
    tags: const ['live-headless-agent'],
    skip: !enabled,
  );
}
