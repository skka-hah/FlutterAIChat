import 'dart:collection';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('keeps accepted changes across consecutive auto-compactions', () async {
    const change = '仅保留已正式发布的变化';
    final storage = DatabaseHelper(
      databaseName: 'turn_harness_auto_compaction_restart_test.db',
    );
    final groupId = await storage.insertGroup(
      ChatGroup(
        title: 'Turn Harness Auto Compaction Restart',
      ),
    );
    final turnRepository = ChatTurnRepository(storage);
    final eventRepository = ChatEventRepository(storage);
    final snapshotRepository = SessionContextSnapshotRepository(storage);
    final turnId = await turnRepository.createTurn(
      ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: '先联网查 Claude 最新动态，再继续分析',
        providerStateJson: const {
          'runtime_context': {
            'seeded_user_messages': [
              {
                'kind': 'start',
                'text': '先联网查 Claude 最新动态，再继续分析',
                'messageId': 42,
              },
              {'kind': 'start', 'text': change, 'messageId': 43},
            ],
          },
        },
      ),
    );
    final turn = (await turnRepository.getTurn(turnId))!;

    final plannerService = _SequencedPlannerService([
      for (var i = 1; i <= 2; i++)
        ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_web_$i',
              toolName: 'web_search',
              arguments: {'query': 'Claude latest news 2026'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_$i'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'runtime',
          isTerminal: false,
        ),
      const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: '已基于压缩后的上下文继续完成分析。',
        diagnosticCode: 'planner_action_respond',
        providerState: {'response_id': 'resp_3'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'runtime',
        isTerminal: true,
      ),
    ]);

    var summaryCalls = 0;
    final sessionContextService = SessionContextService(
      chatTurnRepository: turnRepository,
      chatEventRepository: eventRepository,
      snapshotRepository: snapshotRepository,
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: _testTokenBudgetService(
        maxContextTokens: 2000,
        reservedOutputTokens: 200,
        safetyMarginTokens: 100,
      ),
      summaryService: SessionSummaryService(
        summaryGenerator: (_) async {
          summaryCalls++;
          return '<summary>Current Work: continue researching Claude updates</summary>';
        },
      ),
      chatService: ChatService(llm: _FakeBaseLlm()),
    );

    final harness = TurnHarness(
      plannerService: plannerService,
      turnRepository: turnRepository,
      eventRepository: eventRepository,
      transcriptBuilderService: TranscriptBuilderService(
        eventRepository: eventRepository,
      ),
      turnVerifier: TurnVerifier(),
      toolCallService: ToolCallService(
        toolExecutor: ToolExecutor(chatStorage: storage),
      ),
      decisionToolCallExecutor: _FakeDecisionToolCallExecutor(
        eventRepository: eventRepository,
      ),
      sessionContextService: sessionContextService,
      limits: const AgentLoopLimits(maxIterations: 4),
      chatStorage: storage,
    );

    final emitted = await harness
        .runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: '你是一个助手'),
        )
        .toList();

    expect(
      emitted.map((event) => event.eventType),
      contains(ChatEventType.contextCompacted),
    );

    final turns = await turnRepository.getTurnsByGroup(groupId);
    expect(turns, hasLength(3));
    expect(summaryCalls, 2);
    expect(turns.first.id, turnId);
    expect(turns.first.stopReason, 'auto_compacted_continue');
    expect(turns.first.status, ChatTurnStatus.completed);
    expect(turns.last.id, isNot(turnId));
    expect(turns.last.status, ChatTurnStatus.completed);
    final continued = await eventRepository.listEventsByTurn(turns.last.id!);
    expect(ChatEvent.firstInputMessageId(continued, groupId), 42);
    expect(continued.where((e) => e.eventType == ChatEventType.userMessage),
        isEmpty);
    expect(turns.last.finalResponseText, '已基于压缩后的上下文继续完成分析。');

    expect(plannerService.seenTurnIds, hasLength(3));
    expect(plannerService.seenTurnIds.first, turnId);
    expect(plannerService.seenTurnIds.last, isNot(turnId));
    for (final input in plannerService.capturedCarrierTexts) {
      expect(change.allMatches(input.join('\n')), hasLength(1));
    }

    final continuationPlannerInput =
        plannerService.capturedCarrierTexts.last.join('\n');
    expect(continuationPlannerInput, contains('Current Work'));
    expect(continuationPlannerInput,
        contains('https://example.com/claude-latest/1'));
    expect(continuationPlannerInput, isNot(contains('call_web_1')));
    expect(continuationPlannerInput, contains(turn.userInput));
    // Match the reminder for this continuation, regardless of locale or copy.
    final state = await sessionContextService.buildPlannerContextState(
      groupId: groupId,
      currentTurnId: turns.last.id!,
      currentTurnTranscript: const [],
      config: ChatConfig(systemPrompt: '你是一个助手'),
    );
    final reminder = state.continuationReminder!.text;
    expect(reminder.trim(), isNotEmpty);
    final items = plannerService.capturedCarrierTexts.last;
    final summaryIndex =
        items.indexWhere((text) => text.contains('Current Work'));
    expect(summaryIndex, isNonNegative);
    expect(items.where((text) => text == reminder), hasLength(1));
    expect(items.indexOf(reminder), greaterThan(summaryIndex));
    expect(
      (await snapshotRepository.getLatestByGroup(groupId))!.summaryText,
      isNot(contains(reminder)),
    );
    expect(
      continuationPlannerInput,
      isNot(contains('web_search query: Claude latest news 2026')),
    );

    final nextTurnId = await turnRepository.createTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.running,
      userInput: turn.userInput,
    ));
    final next = await sessionContextService.buildPlannerContextState(
      groupId: groupId,
      currentTurnId: nextTurnId,
      currentTurnTranscript: const [],
      config: ChatConfig(systemPrompt: ''),
    );
    expect(next.continuationReminder, isNull);
    final independent = await sessionContextService.planActiveTurnCompaction(
      groupId: groupId,
      currentTurnId: nextTurnId,
      currentTurnTranscript: [
        ChatEvent(
          turnId: nextTurnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          content: 'unrelated data ' * 300,
        ),
      ],
      config: ChatConfig(systemPrompt: ''),
      boundaryEventId: 1,
    );
    expect(independent!.continuationSummaryText, isNot(contains(change)));
    await storage.deleteGroup(groupId);
  });
}

SessionTokenBudgetService _testTokenBudgetService({
  required int maxContextTokens,
  required int reservedOutputTokens,
  required int safetyMarginTokens,
}) {
  return SessionTokenBudgetService(
    modelBudgetRegistry: ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: const {},
      fallbackProfile: ModelBudgetProfile(
        modelId: 'test-fallback',
        maxContextTokens: maxContextTokens,
        reservedOutputTokens: reservedOutputTokens,
        reasoningReserveTokens: 0,
        safetyMarginTokens: safetyMarginTokens,
        compactionConfig: const ContextCompactionConfig(
          autoCompactBufferTokens: 0,
        ),
      ),
    ),
  );
}

class _SequencedPlannerService extends AgentPlannerService {
  final Queue<ModelTurnDecision> _decisions;
  final List<int> seenTurnIds = [];
  final List<List<String>> capturedCarrierTexts = [];

  _SequencedPlannerService(List<ModelTurnDecision> decisions)
      : _decisions = Queue<ModelTurnDecision>.from(decisions),
        super(llm: _FakeBaseLlm());

  @override
  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    seenTurnIds.add(turn.id!);
    capturedCarrierTexts.add(
      carriers.map((carrier) {
        if (carrier is SyntheticCarrier) {
          return carrier.content;
        }
        if (carrier is RawAssistantCarrier) {
          return carrier.rawJson.toString();
        }
        return carrier.toString();
      }).toList(growable: false),
    );
    return _decisions.removeFirst();
  }
}

class _FakeDecisionToolCallExecutor implements DecisionToolCallExecutor {
  final ChatEventRepository eventRepository;

  _FakeDecisionToolCallExecutor({
    required this.eventRepository,
  });

  @override
  Stream<DecisionToolExecutionUpdate> executeDecisionToolCalls({
    required ChatTurn turn,
    required ModelTurnDecision decision,
    required ChatConfig config,
    required int consecutiveFailures,
    int? sharedStepId,
    bool Function()? hasTimeRemaining,
  }) async* {
    final toolCall = decision.toolCalls.single;
    final event = await eventRepository.appendToolResult(
      turnId: turn.id!,
      groupId: turn.groupId,
      content: '已执行联网搜索',
      payloadJson: {
        'toolName': toolCall.toolName,
        'status': ToolExecutionStatus.success.name,
        'summary': '已执行联网搜索',
        'providerCallId': toolCall.providerCallId,
        'data': {
          'query': 'Claude latest news 2026',
          // Multiple distinct CJK excerpts exceed the small test budget
          // even after the projector bounds a single search snippet.
          'results': [
            for (var i = 1; i <= 5; i++)
              {
                'title': 'Claude latest update $i',
                'url': 'https://example.com/claude-latest/$i',
                'snippet': '本次产品变更的详细说明' * 40,
              },
          ],
        },
      },
    );
    yield DecisionToolExecutionUpdate.event(event);
    yield const DecisionToolExecutionUpdate.summary(
      DecisionToolExecutionSummary(
        executedToolCount: 1,
      ),
    );
  }
}

class _FakeBaseLlm extends BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'runtime';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return '<summary>unused</summary>';
  }
}
