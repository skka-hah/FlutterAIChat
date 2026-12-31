import 'dart:async';
import 'dart:collection';

import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/agent/stop_verification_result.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';


Future<ToolPolicyService> createToolPolicyService() async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return ToolPolicyService(
    repository: AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    ),
  );
}

class FakePlannerService extends AgentPlannerService {
  final Queue<AgentAction> actions;
  final List<List<ChatEvent>> capturedTranscripts = [];

  FakePlannerService(List<AgentAction> actions)
      : actions = Queue<AgentAction>.from(actions),
        super(llm: NoopBaseLLM());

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
    capturedTranscripts.add(List<ChatEvent>.from(transcript));
    return decisionFromAction(actions.removeFirst());
  }
}

SessionTokenBudgetService testTokenBudgetService({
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

class NativeDecisionPlannerService extends AgentPlannerService {
  final Queue<ModelTurnDecision> decisions;
  int nativeDecisionCalls = 0;

  NativeDecisionPlannerService(List<ModelTurnDecision> decisions)
      : decisions = Queue<ModelTurnDecision>.from(decisions),
        super(llm: NoopBaseLLM());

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
    nativeDecisionCalls += 1;
    final decision = decisions.removeFirst();
    return decision.copyWith(
      providerStyle:
          decision.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      modelName: decision.modelName ?? 'gpt-5.4',
    );
  }
}

class RecordingDecisionPlannerService extends AgentPlannerService {
  final Queue<ModelTurnDecision> decisions;
  final bool fillMissingRuntimeMetadata;
  final List<List<ChatMessage>?> capturedPlannerMessages = [];
  int planCalls = 0;

  RecordingDecisionPlannerService(
    List<ModelTurnDecision> decisions, {
    this.fillMissingRuntimeMetadata = true,
  })  : decisions = Queue<ModelTurnDecision>.from(decisions),
        super(llm: NoopBaseLLM());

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
    planCalls += 1;
    capturedPlannerMessages.add(
      carriers.isEmpty
          ? null
          : [
              for (final c in carriers)
                if (c is SyntheticCarrier)
                  ChatMessage(
                      text: c.content,
                      role: c.role == SyntheticRole.user
                          ? MessageRole.user
                          : c.role == SyntheticRole.system
                              ? MessageRole.system
                              : MessageRole.user)
                else if (c is RawAssistantCarrier)
                  ChatMessage(
                      text: (c.rawJson['content'] as String?) ?? '',
                      role: MessageRole.assistant)
            ],
    );
    final decision = decisions.removeFirst();
    if (!fillMissingRuntimeMetadata) {
      return decision;
    }
    return decision.copyWith(
      providerStyle:
          decision.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      modelName: decision.modelName ?? 'gpt-5.4',
    );
  }
}

class QueueingDecisionPlannerService extends RecordingDecisionPlannerService {
  final FollowUpDispatchQueue queue;
  final int queueAfterCall;
  final SendMessageRequest queuedRequest;

  QueueingDecisionPlannerService({
    required this.queue,
    required this.queueAfterCall,
    required this.queuedRequest,
    required List<ModelTurnDecision> decisions,
  }) : super(decisions);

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
    final decision = await super.planNextDecision(
      turn: turn,
      transcript: transcript,
      steps: steps,
      config: config,
      limits: limits,
      carriers: carriers,
      historyReminder: historyReminder,
      activeApiStyle: activeApiStyle,
      currentTurnRunning: currentTurnRunning,
    );
    if (planCalls == queueAfterCall) {
      queue.enqueue(groupId: turn.groupId, request: queuedRequest);
    }
    return decision;
  }
}

class FixtureToolHandler extends ToolHandler {
  @override
  final ToolDefinition definition;
  final ToolResult Function(ToolExecutionContext) _run;

  FixtureToolHandler(String name, this._run, {bool explicitApproval = false})
      : definition = ToolDefinition(
          name: name,
          requiresExplicitApproval: explicitApproval,
          isConcurrencySafe: true,
          argumentSchema: const ToolArgumentSchema(
            properties: {
              'input':
                  ToolArgumentProperty.string(description: 'Sample input.'),
            },
            required: ['input'],
          ),
        );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async =>
      _run(context);
}

class QueuedNativeDecisionLLM implements BaseLLM {
  final Queue<ModelTurnDecision> decisions;
  final offeredTools = <Set<String>>[];
  List<PlannerContextCarrier> lastCarriers = const [];
  Future<void> Function()? onNextRequest;

  QueuedNativeDecisionLLM(List<ModelTurnDecision> decisions)
      : decisions = Queue<ModelTurnDecision>.from(decisions);

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'queued-native-decision';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    if (decisions.isEmpty) {
      throw StateError('No more queued native decisions');
    }
    offeredTools.add(availableTools.map((tool) => tool.name).toSet());
    lastCarriers = carriers;
    final onRequest = onNextRequest;
    onNextRequest = null;
    if (onRequest != null) await onRequest();
    return decisions.removeFirst();
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

class AssertingLoopPlannerLLM implements BaseLLM {
  int planCalls = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    planCalls += 1;
    final joinedText = carriers
        .map((c) => c is SyntheticCarrier
            ? c.content
            : c is RawAssistantCarrier
                ? ((c.rawJson['content'] as String?) ?? '')
                : '')
        .join('\n');

    if (planCalls == 1) {
      expect(joinedText, contains('历史结论：数据库版本线索在发布记录里。'));
      expect(joinedText, contains('继续确认版本并整理结果'));
      expect(
        availableTools.map((tool) => tool.name).toList(),
        containsAll(['search_chat_history', 'Write']),
      );
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'call_1',
            toolName: 'search_chat_history',
            arguments: {'query': '数据库版本'},
            sequence: 1,
          ),
        ],
        assistantMessage: '我先检索历史记录。',
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_1'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    if (planCalls == 2) {
      expect(joinedText, contains('search_chat_history'));
      expect(joinedText, contains('数据库版本'));
      expect(joinedText, contains('search_chat_history query: 数据库版本'));
      expect(joinedText, contains('1. 数据库版本是 7'));
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'call_2',
            toolName: 'Write',
            arguments: {
              'file_path': 'notes/version.md',
              'content': '数据库版本是 7',
            },
            sequence: 1,
          ),
        ],
        assistantMessage: '我把确认结果写入文件。',
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_2'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    expect(planCalls, 3);
    expect(joinedText, contains('Write'));
    expect(joinedText, contains('notes/version.md'));
    expect(joinedText, contains('Write path: notes/version.md'));
    return const ModelTurnDecision(
      toolCalls: [],
      assistantMessage: '数据库版本已确认，并已记录到 notes/version.md。',
      diagnosticCode: 'planner_action_respond',
      providerState: {'response_id': 'resp_3'},
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      modelName: 'gpt-5.4',
      isTerminal: true,
    );
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

class AssertingQuestionLoopPlannerLLM implements BaseLLM {
  int planCalls = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    planCalls += 1;
    final joinedText = carriers
        .map((c) => c is SyntheticCarrier
            ? c.content
            : c is RawAssistantCarrier
                ? ((c.rawJson['content'] as String?) ?? '')
                : '')
        .join('\n');

    if (planCalls == 1) {
      expect(joinedText, contains('帮我确定存储方案'));
      expect(availableTools.map((tool) => tool.name),
          contains('ask_user_question'));
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'ask_call_1',
            toolName: 'ask_user_question',
            arguments: {
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
            },
            sequence: 1,
          ),
        ],
        assistantMessage: null,
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_ask_1'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    expect(planCalls, 2);
    expect(joinedText, contains('Storage: SQLite'));
    expect(joinedText, contains('SQLite'));
    return const ModelTurnDecision(
      toolCalls: [],
      assistantMessage: '建议采用 SQLite 作为当前方案。',
      diagnosticCode: 'planner_action_respond',
      providerState: {'response_id': 'resp_ask_2'},
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      modelName: 'gpt-5.4',
      isTerminal: true,
    );
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

ModelTurnDecision decisionFromAction(AgentAction action) {
  if (action.type == AgentActionType.callTool && action.toolCall != null) {
    return ModelTurnDecision(
      toolCalls: [
        ModelToolCall(
          toolName: action.toolCall!.toolName,
          arguments: action.toolCall!.arguments,
          sequence: 1,
        ),
      ],
      assistantMessage: null,
      diagnosticCode: action.diagnosticCode ?? 'planner_action_call_tool',
      providerState: const {},
      providerStyle: null,
      modelName: null,
      isTerminal: false,
    );
  }

  return ModelTurnDecision(
    toolCalls: const [],
    assistantMessage: action.response,
    diagnosticCode: action.diagnosticCode ?? 'planner_action_respond',
    providerState: const {},
    providerStyle: null,
    modelName: null,
    isTerminal: true,
  );
}

class AlwaysStopVerifier extends TurnVerifier {
  @override
  Future<StopVerificationResult> verifyCanStop({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    List<ChatTurnStep> steps = const [],
    required String latestAssistantText,
    required AgentLoopLimits limits,
  }) async {
    return const StopVerificationResult(canStop: true, reason: 'done');
  }
}

class NeverStopVerifier extends TurnVerifier {
  @override
  Future<StopVerificationResult> verifyCanStop({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    List<ChatTurnStep> steps = const [],
    required String latestAssistantText,
    required AgentLoopLimits limits,
  }) async {
    return const StopVerificationResult(
      canStop: false,
      reason: 'needs_more_work',
    );
  }
}

class FakeToolCallService extends ToolCallService {
  final ToolPreparationResult executeResult;
  final Map<String, ToolDefinition> definitionsByName;
  int executeInvocationCount = 0;

  FakeToolCallService({
    required this.executeResult,
    this.definitionsByName = const {},
  }) : super(
          toolExecutor: ToolExecutor(chatStorage: NoopChatStorage()),
        );

  @override
  ToolDefinition? findDefinition(String toolName) {
    return definitionsByName[toolName] ?? super.findDefinition(toolName);
  }

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    if (onExecutionStarted != null && executeResult.executionStarted) {
      await onExecutionStarted(
        invocation: executeResult.toolInvocation ?? invocation,
        toolAccess: executeResult.toolAccess ??
            const ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'fake_tool',
                title: 'fake_tool',
              ),
              executionDecision: ToolPolicyDecision.autoRun,
              executionPolicyLabel: 'auto_run',
              isVisibleToPlanner: true,
            ),
      );
    }
    executeInvocationCount += 1;
    return executeResult;
  }
}

class SequencedToolCallService extends ToolCallService {
  final Queue<ToolPreparationResult> executeResults;

  SequencedToolCallService(List<ToolPreparationResult> executeResults)
      : executeResults = Queue<ToolPreparationResult>.from(executeResults),
        super(
          toolExecutor: ToolExecutor(chatStorage: NoopChatStorage()),
        );

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final result = executeResults.removeFirst();
    if (onExecutionStarted != null && result.executionStarted) {
      await onExecutionStarted(
        invocation: result.toolInvocation ?? invocation,
        toolAccess: result.toolAccess ??
            const ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'fake_tool',
                title: 'fake_tool',
              ),
              executionDecision: ToolPolicyDecision.autoRun,
              executionPolicyLabel: 'auto_run',
              isVisibleToPlanner: true,
            ),
      );
    }
    return result;
  }
}

class ThrowingToolCallService extends ToolCallService {
  final ToolInvocation invocation;
  final Object error;

  ThrowingToolCallService({
    required this.invocation,
    required this.error,
  }) : super(
          toolExecutor: ToolExecutor(chatStorage: NoopChatStorage()),
        );

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    if (onExecutionStarted != null) {
      await onExecutionStarted(
        invocation: this.invocation,
        toolAccess: const ToolAccessSnapshot(
          definition: ToolDefinition(
            name: 'create_reminder',
            title: 'create_reminder',
          ),
          executionDecision: ToolPolicyDecision.autoRun,
          executionPolicyLabel: 'auto_run',
          isVisibleToPlanner: true,
        ),
      );
    }
    throw error;
  }
}

class InMemoryChatTurnRepository extends ChatTurnRepository {
  final Map<int, ChatTurn> turns = {};

  InMemoryChatTurnRepository() : super(NoopChatStorage());

  @override
  Future<int> createTurn(ChatTurn turn) async {
    final id = turn.id ?? turns.length + 1;
    turns[id] = turn.copyWith(id: id);
    return id;
  }

  @override
  Future<int> createCompactionContinuation(
      int parentTurnId, ChatTurn continuation) async {
    final parent = turns[parentTurnId]!;
    if (parent.status != ChatTurnStatus.running ||
        parent.groupId != continuation.groupId) {
      throw StateError('Invalid compaction owner');
    }
    final id = turns.length + 1;
    turns[id] = continuation.copyWith(id: id);
    turns[parentTurnId] = parent.completeForCompaction(DateTime.now());
    return id;
  }

  @override
  Future<ChatTurn?> getTurn(int id) async => turns[id];

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async {
    final matching =
        turns.values.where((turn) => turn.groupId == groupId).toList();
    matching.sort((left, right) {
      final leftId = left.id ?? 0;
      final rightId = right.id ?? 0;
      return leftId.compareTo(rightId);
    });
    return matching;
  }

  @override
  Future<void> markAwaitingToolConfirmation(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.awaitingToolConfirmation,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markAwaitingUserInteraction(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.awaitingUserInteraction,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markRunning(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.running,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementIterationAndToolCount(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      iterationCount: turn.iterationCount + 1,
      toolCallCount: turn.toolCallCount + 1,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementToolCallCount(int turnId, {int by = 1}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      toolCallCount: turn.toolCallCount + by,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markCompleted(
    int turnId, {
    String? stopReason,
    String? finalResponseText,
  }) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.completed,
      stopReason: stopReason,
      finalResponseText: finalResponseText,
      completedAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markFailed(int turnId, {String? errorMessage}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.failed,
      errorMessage: errorMessage,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementIteration(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      iterationCount: turn.iterationCount + 1,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> updateRuntimeState(
    int turnId, {
    ChatTurnProviderStyle? providerStyle,
    String? modelName,
    Map<String, dynamic>? providerStateJson,
  }) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      providerStyle: providerStyle ?? turn.providerStyle,
      modelName: modelName ?? turn.modelName,
      providerStateJson: providerStateJson ?? turn.providerStateJson,
      updatedAt: DateTime.now(),
    );
  }
}

class InMemoryChatTurnStepRepository extends ChatTurnStepRepository {
  final Map<int, ChatTurnStep> steps = {};

  InMemoryChatTurnStepRepository() : super(NoopChatStorage());

  @override
  Future<int> createStep(ChatTurnStep step) async {
    final id = step.id ?? steps.length + 1;
    steps[id] = step.copyWith(id: id);
    return id;
  }

  @override
  Future<List<ChatTurnStep>> listSteps(int turnId) async {
    final matching =
        steps.values.where((step) => step.turnId == turnId).toList();
    matching.sort((left, right) => left.stepIndex.compareTo(right.stepIndex));
    return matching;
  }

  @override
  Future<ChatTurnStep?> getStep(int id) async => steps[id];

  @override
  Future<void> updateStep(ChatTurnStep step) async {
    steps[step.id!] = step;
  }

  @override
  Future<void> markRunning(int stepId) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.running,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markCompleted(
    int stepId, {
    required String resultSummary,
    Map<String, dynamic>? resultJson,
  }) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.completed,
      resultSummary: resultSummary,
      resultJson: resultJson ?? step.resultJson,
      updatedAt: DateTime.now(),
      completedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markFailed(
    int stepId, {
    required String errorCode,
    String? resultSummary,
    Map<String, dynamic>? resultJson,
  }) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.failed,
      errorCode: errorCode,
      resultSummary: resultSummary ?? step.resultSummary,
      resultJson: resultJson ?? step.resultJson,
      updatedAt: DateTime.now(),
      completedAt: DateTime.now(),
    );
  }
}

class InMemoryChatEventRepository extends ChatEventRepository {
  void Function()? onToolExecutionStarted;
  final List<ChatEvent> events = [];

  InMemoryChatEventRepository() : super(NoopChatStorage());

  @override
  Future<ChatEvent> appendUserMessage({
    required int turnId,
    required int groupId,
    required String content,
    ChatEventUserMessageKind kind = ChatEventUserMessageKind.start,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    Map<String, dynamic>? extraPayloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.userMessage,
      role: MessageRole.user,
      content: content,
      payloadJson: {
        'userMessageKind': kind.name,
        ...?extraPayloadJson,
        if (attachments.isNotEmpty)
          'attachments':
              attachments.map((attachment) => attachment.toJson()).toList(),
      },
    );
  }

  @override
  Future<ChatEvent> appendToolResult({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolResult,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendToolCall({
    required int turnId,
    required int groupId,
    required String toolName,
    required Map<String, dynamic> arguments,
    required String summary,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantToolCall,
      role: MessageRole.assistant,
      content: summary,
      payloadJson: payloadJson ??
          {
            'toolName': toolName,
            'arguments': arguments,
          },
    );
  }

  @override
  Future<ChatEvent> appendToolConfirmation({
    required int turnId,
    required int groupId,
    required String toolName,
    required Map<String, dynamic> arguments,
    required String summary,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantToolConfirmation,
      role: MessageRole.assistant,
      content: summary,
      payloadJson: payloadJson ??
          {
            'toolName': toolName,
            'arguments': arguments,
          },
    );
  }

  @override
  Future<ChatEvent> appendToolExecutionStarted({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    onToolExecutionStarted?.call();
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolExecutionStarted,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantQuestionPrompt({
    required int turnId,
    required int groupId,
    required AskUserQuestionRequest request,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantQuestionPrompt,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson ?? request.toJson(),
    );
  }

  @override
  Future<ChatEvent> appendUserInteractionResult({
    required int turnId,
    required int groupId,
    required AskUserQuestionResponse response,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.userInteractionResult,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson ?? response.toJson(),
    );
  }

  @override
  Future<ChatEvent> appendToolError({
    required int turnId,
    required int groupId,
    required String content,
    String? errorCode,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolError,
      role: MessageRole.system,
      content: content,
      status: errorCode,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTextDelta({
    required int turnId,
    required int groupId,
    required String content,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTextDelta,
      role: MessageRole.assistant,
      content: content,
    );
  }

  @override
  Future<ChatEvent> appendAssistantReasoningDelta({
    required int turnId,
    required int groupId,
    required String content,
    required String scope,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantReasoningDelta,
      role: MessageRole.assistant,
      content: content,
      payloadJson: {'scope': scope, ...?payloadJson},
    );
  }

  @override
  Future<ChatEvent> appendAssistantPlannerMessage({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantPlannerMessage,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTextFinal({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTextFinal,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTurnSnapshot({
    required int turnId,
    required int groupId,
    required ChatTurnProviderStyle apiStyle,
    required Map<String, dynamic> rawAssistantMessageJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTurnSnapshot,
      role: MessageRole.assistant,
      content: '',
      payloadJson: {
        'apiStyle': apiStyle.name,
        'rawAssistantMessage': rawAssistantMessageJson,
      },
    );
  }

  @override
  Future<ChatEvent> appendFinalAnswer({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.finalAnswer,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendTurnStatus({
    required int turnId,
    required int groupId,
    required String content,
    int? continuedFromMessageId,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.turnStatus,
      role: MessageRole.system,
      content: content,
      payloadJson: continuedFromMessageId == null
          ? null
          : {'continuedFromMessageId': continuedFromMessageId},
    );
  }

  @override
  Future<List<ChatEvent>> listEventsByTurn(int turnId) async {
    return events.where((event) => event.turnId == turnId).toList();
  }

  @override
  Future<List<ChatEvent>> listEventsByGroup(int groupId) async {
    return events.where((event) => event.groupId == groupId).toList();
  }

  Future<ChatEvent> _append({
    required int turnId,
    required int groupId,
    required ChatEventType eventType,
    MessageRole? role,
    String? content,
    Map<String, dynamic>? payloadJson,
    String? status,
  }) async {
    final event = ChatEvent(
      id: events.length + 1,
      turnId: turnId,
      groupId: groupId,
      sequence: events.where((item) => item.turnId == turnId).length + 1,
      eventType: eventType,
      role: role,
      content: content,
      payloadJson: payloadJson,
      status: status,
    );
    events.add(event);
    return event;
  }
}

class FakeDecisionToolCallExecutor implements DecisionToolCallExecutor {
  final List<DecisionExecutorCall> executeCalls = [];
  final List<DecisionToolExecutionUpdate> updates;

  FakeDecisionToolCallExecutor({
    this.updates = const [],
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
    executeCalls.add(
      DecisionExecutorCall(
        turn: turn,
        decision: decision,
        consecutiveFailures: consecutiveFailures,
        sharedStepId: sharedStepId,
      ),
    );
    for (final update in updates) {
      yield update;
    }
  }
}

class DecisionExecutorCall {
  final ChatTurn turn;
  final ModelTurnDecision decision;
  final int consecutiveFailures;
  final int? sharedStepId;

  DecisionExecutorCall({
    required this.turn,
    required this.decision,
    required this.consecutiveFailures,
    required this.sharedStepId,
  });
}

class StubSessionContextService extends SessionContextService {
  final List<PlannerContextCall> calls = [];

  StubSessionContextService()
      : super(
          chatTurnRepository: InMemoryChatTurnRepository(),
          chatEventRepository: InMemoryChatEventRepository(),
          snapshotRepository: SessionContextSnapshotRepository(
            NoopChatStorage(),
          ),
          chatStorage: NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: SessionTokenBudgetService(),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: NoopBaseLLM()),
        );

  @override
  Future<List<ChatMessage>> buildPlannerMessages({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
  }) async {
    calls.add(
      PlannerContextCall(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: List<ChatEvent>.from(currentTurnTranscript),
      ),
    );
    return [
      ChatMessage(
        text: 'ctx-call-${calls.length}',
        role: MessageRole.system,
        status: MessageStatus.completed,
      ),
    ];
  }

  @override
  Future<PlannerIteration> preparePlannerIteration({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) async {
    final messages = await buildPlannerMessages(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
    );
    final carriers = messages
        .map(
          (message) => message.role == MessageRole.system
              ? SyntheticCarrier.system(message.text)
              : SyntheticCarrier.user(message.text),
        )
        .toList(growable: false);
    return (carriers: carriers, compaction: null, historyReminder: null);
  }
}

/// Forces a continuation immediately after the first successful lookup.
class CompactAfterLookup extends StubSessionContextService {
  bool compacted = false;

  @override
  Future<PlannerIteration> preparePlannerIteration({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) async {
    if (compacted ||
        currentTurnTranscript.lastOrNull?.eventType !=
            ChatEventType.toolResult) {
      return (
        carriers:
            SessionContextService.transcriptCarriers(currentTurnTranscript),
        compaction: null,
        historyReminder: null,
      );
    }
    compacted = true;
    final boundary = currentTurnTranscript.last.id!;
    return (
      carriers: <PlannerContextCarrier>[],
      compaction: ActiveTurnCompactionApplyResult(
        snapshot: SessionContextSnapshot(
          groupId: groupId,
          summaryText: '已查到线路通行',
          coveredUntilTurnId: currentTurnId,
          coveredUntilEventId: boundary,
        ),
        coveredUntilTurnId: currentTurnId,
        coveredUntilEventId: boundary,
        continuationUserInput: currentTurnTranscript.first.content!,
        continuationUpdates: const [],
        didWriteBoundary: true,
      ),
      historyReminder: null,
    );
  }
}

class PlannerContextCall {
  final int groupId;
  final int currentTurnId;
  final List<ChatEvent> currentTurnTranscript;

  const PlannerContextCall({
    required this.groupId,
    required this.currentTurnId,
    required this.currentTurnTranscript,
  });
}

class NoopBaseLLM implements BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'noop';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async =>
      null;

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async => '';
}

class NoopChatStorage implements ChatStorage {
  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) async => 1;

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async =>
      null;

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async =>
      null;

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async =>
      const [];

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) async {}

  @override
  Future<void> deleteGroup(int groupId) => throw UnimplementedError();

  @override
  Future<void> deleteGroupMessages(int groupId) => throw UnimplementedError();

  @override
  Future<void> deleteMessage(int id) => throw UnimplementedError();

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) async => const [];

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async => const [];

  @override
  Future<int> getNextEventSequence(int turnId) async => 1;

  @override
  Future<List<ChatGroup>> getAllGroups() => throw UnimplementedError();

  @override
  Future<int> getGroupMessageCount(int groupId) => throw UnimplementedError();

  @override
  Future<ChatGroup?> getLatestGroup() => throw UnimplementedError();

  @override
  Future<ChatGroup?> getGroupById(int id) async => ChatGroup(
        id: id,
        title: 'stub',
      );

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) async =>
      1;

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) async {}

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Stream<ChatMessage> messagesForSearch(int groupId, {int? beforeMessageId}) =>
      const Stream.empty();

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async => const [];

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) =>
      throw UnimplementedError();

  @override
  Future<ChatTurn?> getTurn(int id) async => null;

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async => const [];

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async => null;

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async => const [];

  @override
  Future<int> insertEvent(ChatEvent event) => throw UnimplementedError();

  @override
  Future<int> insertGroup(ChatGroup group) => throw UnimplementedError();

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) =>
      throw UnimplementedError();

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) =>
      throw UnimplementedError();

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) =>
      throw UnimplementedError();

  @override
  Future<int> insertSessionContextSnapshot(SessionContextSnapshot snapshot) =>
      throw UnimplementedError();

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      throw UnimplementedError();

  @override
  Future<int> insertTurn(ChatTurn turn) => throw UnimplementedError();

  @override
  Future<int> insertTurnStep(ChatTurnStep step) => throw UnimplementedError();

  @override
  Future<bool> testDatabaseConnection() async => true;

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Future<void> updateGroupLastMessageTime(int groupId) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupSystemPrompt(int groupId, String? systemPrompt) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupTitle(int groupId, String title,
          {bool isSummarized = true}) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessage(int id, String newText) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) =>
      throw UnimplementedError();

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) =>
      throw UnimplementedError();

  @override
  Future<void> updateSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      throw UnimplementedError();

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required contentType,
    String? payloadJson,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateTurn(ChatTurn turn) => throw UnimplementedError();

  @override
  Future<void> updateTurnStep(ChatTurnStep step) => throw UnimplementedError();
}
