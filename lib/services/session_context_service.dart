import 'attachments/document_input.dart';
import 'compacted_web_sources.dart';
import '../models/agent/agent_loop_limits.dart';
import '../models/chat_event.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat/send_message_request.dart';
import '../models/chat_message.dart';
import '../models/chat_turn.dart';
import '../models/context/model_context_item.dart';
import '../models/context/planner_context_carrier.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/resolved_model_budget.dart';
import '../models/response/message_content_type.dart';
import '../models/session/context_compaction_config.dart';
import '../models/session/session_context_snapshot.dart';
import '../models/session/session_runtime_config.dart';
import '../models/tool/tool_result.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../repositories/session_context_snapshot_repository.dart';
import '../repositories/session_runtime_config_repository.dart';
import '../storage/chat_storage.dart';
import '../utils/logger.dart';
import 'chat_service.dart';
import 'interrupted_turn_context.dart';
import 'prompt/prompt_locale.dart';
import 'prompt/runtime_user_context_service.dart';
import 'prompt/user_context_message_builder.dart';
import 'prompt/repeat_tool_reminder.dart';
import 'prompt/web_lookup_reminder.dart';
import 'web_lookup_budget.dart';
import 'session_runtime_marker_service.dart';
import 'session_context_projector.dart';
import 'session_llm_config_resolver.dart';
import 'session_summary_service.dart';
import 'session_token_budget_service.dart';
import 'skills/skill_invocation_guard.dart';
import 'tool_result_context_projector.dart';

class SessionContextTurnSegment {
  final int turnId;
  final List<ChatMessage> messages;
  final List<PlannerContextCarrier> carriers;
  final int estimatedTokens;

  /// Only for summarizing completed turns. Planner replay uses raw snapshots.
  final ChatEvent? deliveredAnswer;

  const SessionContextTurnSegment({
    required this.turnId,
    required this.messages,
    required this.carriers,
    required this.estimatedTokens,
    this.deliveredAnswer,
  });

  Iterable<ChatMessage> get _summaryMessages sync* {
    yield* messages;
    final answer = deliveredAnswer;
    if (answer == null || answer.payloadJson?['deliveryOnly'] == true) return;
    final text = answer.content?.trim() ?? '';
    if (text.isEmpty) return;
    // Side-model requests flatten assistant messages into user carriers.
    // Keep authorship explicit in the historical text itself.
    yield ChatMessage(
      text: 'Previously delivered assistant answer (for reference only)\n$text',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      timestamp: answer.createdAt,
    );
  }
}

/// One decision uses one freshly evaluated context. A compaction replaces the
/// current turn, so its pre-boundary carriers must never reach the planner.
/// `onRequestDispatched` records replayable context at the model handoff.
typedef PlannerIteration = ({
  List<PlannerContextCarrier> carriers,
  ActiveTurnCompactionApplyResult? compaction,
  String? historyReminder,
  void Function()? onRequestDispatched,
});

/// Request-only clock sample placed after the input or tool batch it followed.
typedef PlannerClockSample = ({int afterSequence, String text});

class SessionContextBuildResult {
  final String modelName;
  final ResolvedModelBudget resolvedBudget;
  final String resolvedSystemPrompt;
  final int systemPromptTokens;
  final List<ChatMessage> runtimeUserContextMessages;

  /// Live clock and recalled memory, rendered at the end of the request.
  final ChatMessage? liveRuntimeReminder;

  /// Pure clock samples kept at their original positions during planning.
  final List<PlannerClockSample> plannerClockSamples;
  final int runtimeUserContextTokens;
  final SessionContextSnapshot? activeSnapshot;

  /// Ephemeral task reminder after an active-turn snapshot. Also included in
  /// currentTurnMessages for consumers using the message representation.
  final ChatMessage? continuationReminder;

  /// Transient tool guidance, excluded from history and summaries.
  final ChatMessage? toolReminder;
  final List<SessionContextTurnSegment> recentSegments;
  final List<ChatMessage> currentTurnMessages;
  final SessionPlannerBudgetEvaluation budgetEvaluation;
  final bool didCompactHistory;

  /// A conditional runtime hint, never part of the transcript or summary.
  final String? historyReminder;

  /// A failed optional summary can wait while the selected input still fits.
  final bool deferActiveCompaction;

  const SessionContextBuildResult({
    required this.modelName,
    required this.resolvedBudget,
    required this.resolvedSystemPrompt,
    required this.systemPromptTokens,
    required this.runtimeUserContextMessages,
    this.liveRuntimeReminder,
    this.plannerClockSamples = const [],
    required this.runtimeUserContextTokens,
    required this.activeSnapshot,
    this.continuationReminder,
    this.toolReminder,
    required this.recentSegments,
    required this.currentTurnMessages,
    required this.budgetEvaluation,
    required this.didCompactHistory,
    this.historyReminder,
    this.deferActiveCompaction = false,
  });

  List<ChatMessage> get plannerMessages => [
        ...runtimeUserContextMessages,
        if (activeSnapshot != null)
          ChatMessage(
            text: activeSnapshot!.summaryText,
            role: MessageRole.system,
            timestamp: activeSnapshot!.updatedAt,
            status: MessageStatus.completed,
          ),
        ...recentSegments.expand((segment) => segment.messages),
        ...currentTurnMessages,
        if (liveRuntimeReminder case final reminder?) reminder,
      ];
}

class ManualSessionCompactionResult {
  final SessionContextSnapshot? snapshot;
  final bool didCompactHistory;

  const ManualSessionCompactionResult({
    required this.snapshot,
    required this.didCompactHistory,
  });
}

class ActiveTurnCompactionPlan {
  final String continuationSummaryText;
  final int coveredUntilTurnId;
  final int coveredUntilEventId;

  const ActiveTurnCompactionPlan({
    required this.continuationSummaryText,
    required this.coveredUntilTurnId,
    required this.coveredUntilEventId,
  });
}

typedef _PreparedCompaction = ({
  String userInput,
  String summaryText,
  List<String> updates,
});

class ActiveTurnCompactionApplyResult {
  /// Host-only continuation state, scoped to the immediately preceding snapshot.
  static const updatesKey = 'compacted_user_updates';

  final SessionContextSnapshot snapshot;
  final int coveredUntilTurnId;
  final int coveredUntilEventId;
  final String continuationUserInput;

  /// Bounded user entries already projected in the snapshot, oldest first.
  final List<String> continuationUpdates;
  final bool didWriteBoundary;
  final ChatEvent? boundaryEvent;

  const ActiveTurnCompactionApplyResult({
    required this.snapshot,
    required this.coveredUntilTurnId,
    required this.coveredUntilEventId,
    required this.continuationUserInput,
    required this.continuationUpdates,
    required this.didWriteBoundary,
    this.boundaryEvent,
  });
}

class SessionContextService {
  static const String _tag = 'SessionContextService';
  // Architecture:
  // - docs/architecture/append-only-transcript.md
  // - docs/architecture/session-context-management.md
  //
  // Invariant:
  // - currentTurnTranscript is projected as append-only semantic truth.
  // - provider runtime metadata must not filter transcript events.

  SessionContextService({
    required ChatTurnRepository chatTurnRepository,
    required ChatEventRepository chatEventRepository,
    required SessionContextSnapshotRepository snapshotRepository,
    required ChatStorage chatStorage,
    required SessionContextProjector contextProjector,
    required SessionTokenBudgetService tokenBudgetService,
    required SessionSummaryService summaryService,
    required ChatService chatService,
    RuntimeUserContextService? runtimeUserContextService,
    UserContextMessageBuilder? userContextMessageBuilder,
    ToolResultContextProjector? toolResultContextProjector,
    AppSettingsRepository? settingsRepository,
    SessionRuntimeConfigRepository? runtimeConfigRepository,
    SessionLlmConfigResolver? runtimeConfigResolver,
  })  : _chatTurnRepository = chatTurnRepository,
        _chatEventRepository = chatEventRepository,
        _snapshotRepository = snapshotRepository,
        _chatStorage = chatStorage,
        _contextProjector = contextProjector,
        _tokenBudgetService = tokenBudgetService,
        _summaryService = summaryService,
        _chatService = chatService,
        _runtimeUserContextService =
            runtimeUserContextService ?? RuntimeUserContextService(),
        _userContextMessageBuilder =
            userContextMessageBuilder ?? const UserContextMessageBuilder(),
        _toolResultContextProjector =
            toolResultContextProjector ?? const ToolResultContextProjector(),
        _settingsRepository = settingsRepository,
        _runtimeConfigRepository = runtimeConfigRepository,
        _runtimeConfigResolver = runtimeConfigResolver;

  final ChatTurnRepository _chatTurnRepository;
  final ChatEventRepository _chatEventRepository;
  final SessionContextSnapshotRepository _snapshotRepository;
  final ChatStorage _chatStorage;
  final SessionContextProjector _contextProjector;
  final SessionTokenBudgetService _tokenBudgetService;
  final SessionSummaryService _summaryService;
  final ChatService _chatService;
  final RuntimeUserContextService _runtimeUserContextService;
  final UserContextMessageBuilder _userContextMessageBuilder;
  final ToolResultContextProjector _toolResultContextProjector;
  final AppSettingsRepository? _settingsRepository;
  final SessionRuntimeConfigRepository? _runtimeConfigRepository;
  final SessionLlmConfigResolver? _runtimeConfigResolver;
  static const _plannerClockLimit = 128;
  static const _plannerClocksPerTurn = 8;
  final _plannerClocks = <(int, int), List<PlannerClockSample>>{};

  Future<ManualSessionCompactionResult> compactCompletedHistoryForGroup({
    required int groupId,
    int? keepRecentCompletedTurns,
  }) async {
    final existingSnapshot =
        await _snapshotRepository.getLatestByGroup(groupId);
    final allTurns = await _chatTurnRepository.getTurnsByGroup(groupId);
    final historyTurns = allTurns.where((turn) {
      final turnId = turn.id;
      if (turnId == null) {
        return false;
      }
      if (existingSnapshot != null &&
          turnId <= existingSnapshot.coveredUntilTurnId) {
        return false;
      }
      return turn.status == ChatTurnStatus.completed ||
          InterruptedTurnContext.supports(turn);
    }).toList(growable: false);
    if (historyTurns.length <= 1) {
      return ManualSessionCompactionResult(
        snapshot: existingSnapshot,
        didCompactHistory: false,
      );
    }

    final groupedHistoryEvents = await _loadHistoryEventsByTurn(
      groupId: groupId,
      allowedTurnIds: historyTurns.map((turn) => turn.id!).toSet(),
    );
    final historySegments = _buildHistorySegments(
      historyTurns: historyTurns,
      groupedEvents: groupedHistoryEvents,
    );
    if (historySegments.length <= 1) {
      return ManualSessionCompactionResult(
        snapshot: existingSnapshot,
        didCompactHistory: false,
      );
    }

    final keepCount =
        (keepRecentCompletedTurns ?? 1).clamp(0, historySegments.length - 1);
    final compactCount = historySegments.length - keepCount;
    if (compactCount <= 0) {
      return ManualSessionCompactionResult(
        snapshot: existingSnapshot,
        didCompactHistory: false,
      );
    }

    final compactedSegments =
        historySegments.take(compactCount).toList(growable: false);
    final snapshot = await _rollSummaryForward(
      groupId: groupId,
      existingSnapshot: existingSnapshot,
      compactedSegments: compactedSegments,
    );
    if (snapshot != null) {
      await _persistContextCompactedBoundary(
        groupId: groupId,
        turnId: compactedSegments.last.turnId,
      );
    }
    return ManualSessionCompactionResult(
      snapshot: snapshot ?? existingSnapshot,
      didCompactHistory: snapshot != null,
    );
  }

  Future<List<ChatMessage>> buildPlannerMessages({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
  }) async {
    final state = await buildPlannerContextState(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
    );
    return [
      ...state.runtimeUserContextMessages,
      if (state.activeSnapshot != null)
        _contextProjector
            .projectSnapshotToContext(state.activeSnapshot!.summaryText),
      ...state.recentSegments.expand((segment) => segment.messages),
      ...state.currentTurnMessages,
      if (state.liveRuntimeReminder case final reminder?) reminder,
    ];
  }

  /// Carrier-based replacement for [buildPlannerMessages].
  ///
  /// Reuses [buildPlannerContextState] for compaction / budget decisions but
  /// emits a typed [PlannerContextCarrier] list. Adapters consume this
  /// list and decide how to materialize each carrier into wire format.
  Future<List<PlannerContextCarrier>> buildPlannerCarriers({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
  }) async {
    final state = await buildPlannerContextState(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
    );
    return _projectCarriers(state, currentTurnId, currentTurnTranscript);
  }

  /// Check the budget and project the very same transcript for this decision.
  /// Do not share state across a tool call, a user handoff or another session.
  Future<PlannerIteration> preparePlannerIteration({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) async {
    final state = await _buildContextState(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      limits: limits,
      config: config,
      includePlannerClocks: groupId > 0 &&
          config.run?.groupId == groupId &&
          config.run?.turnId == currentTurnId,
    );
    if (currentTurnTranscript.isNotEmpty &&
        state.budgetEvaluation.shouldCompact) {
      final last = currentTurnTranscript.last;
      final boundary = last.id ?? last.sequence;
      final prepared = await _prepareActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: currentTurnTranscript,
        config: config,
        boundaryEventId: boundary,
        evaluated: state,
      );
      if (prepared != null) {
        final result = _prepareCompactionResult(
          groupId: groupId,
          currentTurnId: currentTurnId,
          boundaryEventId: boundary,
          prepared: prepared,
        );
        return (
          carriers: const <PlannerContextCarrier>[],
          compaction: result,
          historyReminder: null,
          onRequestDispatched: null,
        );
      }
    }
    final clockSamples = state.plannerClockSamples;
    return (
      carriers: _projectCarriers(state, currentTurnId, currentTurnTranscript),
      compaction: null,
      historyReminder: state.historyReminder,
      onRequestDispatched: clockSamples.isEmpty
          ? null
          : () => _recordDispatchedClocks(groupId, currentTurnId, clockSamples),
    );
  }

  void _recordDispatchedClocks(
    int groupId,
    int turnId,
    List<PlannerClockSample> samples,
  ) {
    final key = (groupId, turnId);
    _plannerClocks.remove(key);
    _plannerClocks[key] = samples;
    if (_plannerClocks.length > _plannerClockLimit) {
      _plannerClocks.remove(_plannerClocks.keys.first);
    }
  }

  List<PlannerContextCarrier> _projectCarriers(
    SessionContextBuildResult state,
    int currentTurnId,
    List<ChatEvent> currentTurnTranscript,
  ) {
    final carriers = <PlannerContextCarrier>[];

    // (1) runtime user context (system / user messages, our-side synthesized)
    for (final m in state.runtimeUserContextMessages) {
      carriers.add(_chatMessageToSyntheticCarrier(m));
    }

    // (2) compaction snapshot summary (plain text)
    final snapshot = state.activeSnapshot;
    if (snapshot != null) {
      carriers.add(
        SyntheticCarrier.user(
          '<conversation-summary>\n'
          '已压缩历史上下文：\n'
          '${snapshot.summaryText.trim()}\n'
          '</conversation-summary>',
        ),
      );
    }

    // (3) recent history segments (already pre-projected into carriers)
    for (final segment in state.recentSegments) {
      carriers.addAll(segment.carriers);
    }

    // (4) current turn transcript
    final filteredCurrentTurnTranscript = _filterCurrentTurnTranscript(
      snapshot: state.activeSnapshot,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
    );
    if (state.continuationReminder case final reminder?) {
      carriers.add(_chatMessageToSyntheticCarrier(reminder));
    }
    carriers.addAll(transcriptCarriers(
      filteredCurrentTurnTranscript,
      toolResultContextProjector: _toolResultContextProjector,
      clockSamples: state.plannerClockSamples,
    ));
    if (state.toolReminder case final guidance?) {
      carriers.add(SyntheticCarrier.runtimeReminder(guidance.text));
    }
    carriers.addAll(_attachmentReminderCarriers(filteredCurrentTurnTranscript));
    if (state.liveRuntimeReminder case final reminder?) {
      carriers.add(SyntheticCarrier.runtimeReminder(reminder.text));
    }

    return carriers;
  }

  Future<ActiveTurnCompactionPlan?> planActiveTurnCompaction({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    required int boundaryEventId,
  }) async {
    final prepared = await _prepareActiveTurnCompaction(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
      boundaryEventId: boundaryEventId,
    );
    if (prepared == null) return null;
    return ActiveTurnCompactionPlan(
      continuationSummaryText: prepared.summaryText,
      coveredUntilTurnId: currentTurnId,
      coveredUntilEventId: boundaryEventId,
    );
  }

  Future<_PreparedCompaction?> _prepareActiveTurnCompaction({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    required int boundaryEventId,
    SessionContextBuildResult? evaluated,
  }) async {
    final state = evaluated ??
        await buildPlannerContextState(
          groupId: groupId,
          currentTurnId: currentTurnId,
          currentTurnTranscript: currentTurnTranscript,
          config: config,
        );
    if (!state.budgetEvaluation.shouldCompact ||
        state.deferActiveCompaction ||
        config.sideModelUnavailable) {
      return null;
    }

    final currentTurn = await _chatTurnRepository.getTurn(currentTurnId);
    if (currentTurn == null) {
      throw StateError('Turn $currentTurnId not found');
    }

    final compactedEvents = currentTurnTranscript
        .where((event) => (event.id ?? event.sequence) <= boundaryEventId)
        .toList(growable: false);
    if (compactedEvents.isNotEmpty &&
        compactedEvents.every((event) =>
            SkillInvocationGuard.isActivationReminder(event))) {
      // Compaction cannot shrink the retained preamble. Continue planning
      // instead of starting another segment with exactly the same context.
      return null;
    }
    final sourceMessages = _buildActiveTurnCompactionMessages(
      recentSegments: state.recentSegments,
      compactedEvents: compactedEvents,
    );
    if (sourceMessages.isEmpty) {
      return null;
    }

    final summary = await _summaryService.summarizeHistory(
      previousSummary: state.activeSnapshot?.summaryText,
      historicalMessages: sourceMessages,
      config: await _summaryConfigFor(groupId, config),
    );

    // A continuation has no new user event. Keep a short omitted request in
    // the snapshot itself, without replaying the compacted transcript.
    final request = currentTurn.userInput.trim();
    var text = summary.summaryText;
    if (request.isNotEmpty &&
        request.length <= 1024 &&
        !text.contains(request)) {
      final note = config.promptLocale == PromptLocale.chinese
          ? '本轮原始用户请求（仅供参考）。请结合最新选择和执行进度继续，避免重复已完成的工作。'
          : 'Original user request for this turn (reference only). Continue '
              'from the latest choices and progress. Avoid repeating completed work.';
      text = '$note\n$request\n\n$text';
    }

    // A generated summary may preserve the initial request but drop later
    // decisions. Record only user input, never tool data or runtime reminders.
    final updates = <String>[];
    final runtime = currentTurn
        .providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtime is Map && currentTurn.groupId == groupId) {
      final previous = runtime[ActiveTurnCompactionApplyResult.updatesKey];
      if (previous is Map &&
          previous['turnId'] == state.activeSnapshot?.coveredUntilTurnId &&
          state.activeSnapshot?.coveredUntilEventId != null &&
          previous['entries'] is List) {
        updates.addAll((previous['entries'] as List).whereType<String>());
      }
    }
    var sawFirstInput = false;
    for (final event in compactedEvents) {
      if (event.turnId != currentTurnId || event.groupId != groupId) continue;
      if (event.eventType == ChatEventType.userMessage) {
        final kind = event.userMessageKind;
        if (kind == ChatEventUserMessageKind.start) {
          // A queued request can have multiple starts. A continuation can
          // also receive a new steer before it has any other events.
          if (!sawFirstInput) {
            sawFirstInput = true;
            if (event.payloadJson?['dispatchMode'] !=
                    SendMessageDispatchMode.steer.name &&
                event.content?.trim() == request) {
              continue;
            }
          }
        } else if (kind != ChatEventUserMessageKind.followUp) {
          continue;
        }
      } else if (event.eventType != ChatEventType.userInteractionResult) {
        continue;
      }
      // The interaction transcript already pairs question labels with the
      // submitted answers. Keep that text without any provider IDs.
      final content = event.content?.trim() ?? '';
      if (content.isNotEmpty) updates.add(content);
    }
    final budget = state.budgetEvaluation;
    final estimate = _tokenBudgetService.estimateTextTokens;
    // Reserve the continuation reminder and stay below the next trigger.
    int remainingRoom() =>
        budget.autoCompactTriggerTokens -
        budget.fixedPrefixTokens -
        budget.toolSchemaTokens -
        estimate(_continuationText(request, config.promptLocale)) -
        estimate(text) -
        1;
    final recent = <String>[];
    if (updates.isNotEmpty) {
      final header = config.promptLocale == PromptLocale.chinese
          ? '本任务的用户补充和已答复选项（按时间顺序，冲突时以较新内容为准）：'
          : 'User updates and answers for this task, oldest to newest. '
              'Later updates supersede conflicting earlier ones:';
      var available = remainingRoom().clamp(0, 1024) - estimate(header) - 2;
      for (final update in updates.reversed) {
        // Only whole entries. If the latest correction cannot fit, do not
        // resurrect an older choice by skipping over it.
        if (update.length >= available) break;
        available -= estimate(update) + 1;
        if (available < 0) break;
        recent.add(update);
      }
      if (recent.isNotEmpty) {
        text = '$text\n\n$header\n${recent.reversed.join('\n')}';
      }
    }
    // Preserve user updates first. A turn near its web allowance may
    // need to answer immediately without another chance to recover links.
    text += compactedWebSources(
      events: compactedEvents,
      summary: text,
      availableTokens: remainingRoom(),
      estimate: estimate,
      locale: config.promptLocale,
    );
    return (
      userInput: currentTurn.userInput,
      summaryText: text,
      updates: List<String>.unmodifiable(recent.reversed),
    );
  }

  Future<ActiveTurnCompactionApplyResult?> applyActiveTurnCompaction({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    required int boundaryEventId,
  }) async {
    final prepared = await _prepareActiveTurnCompaction(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
      boundaryEventId: boundaryEventId,
    );
    if (prepared == null) return null;
    return publishActiveCompaction(_prepareCompactionResult(
      groupId: groupId,
      currentTurnId: currentTurnId,
      boundaryEventId: boundaryEventId,
      prepared: prepared,
    ));
  }

  ActiveTurnCompactionApplyResult _prepareCompactionResult({
    required int groupId,
    required int currentTurnId,
    required int boundaryEventId,
    required _PreparedCompaction prepared,
  }) {
    final snapshot = SessionContextSnapshot(
      groupId: groupId,
      summaryText: prepared.summaryText,
      coveredUntilTurnId: currentTurnId,
      coveredUntilEventId: boundaryEventId,
      estimatedTokens:
          _tokenBudgetService.estimateTextTokens(prepared.summaryText),
    );
    return ActiveTurnCompactionApplyResult(
      snapshot: snapshot,
      coveredUntilTurnId: currentTurnId,
      coveredUntilEventId: boundaryEventId,
      continuationUserInput: prepared.userInput,
      continuationUpdates: prepared.updates,
      didWriteBoundary: false,
    );
  }

  /// Publishes the prepared snapshot after a continuation owns the task.
  Future<ActiveTurnCompactionApplyResult> publishActiveCompaction(
      ActiveTurnCompactionApplyResult prepared) async {
    if (prepared.didWriteBoundary) return prepared;
    final snapshot = prepared.snapshot;
    await _snapshotRepository.upsertLatest(snapshot);
    final boundaryEvent = await _persistContextCompactedBoundary(
      groupId: snapshot.groupId,
      turnId: prepared.coveredUntilTurnId,
    );
    final persistedSnapshot =
        await _snapshotRepository.getLatestByGroup(snapshot.groupId) ?? snapshot;
    return ActiveTurnCompactionApplyResult(
      snapshot: persistedSnapshot,
      coveredUntilTurnId: prepared.coveredUntilTurnId,
      coveredUntilEventId: prepared.coveredUntilEventId,
      continuationUserInput: prepared.continuationUserInput,
      continuationUpdates: prepared.continuationUpdates,
      didWriteBoundary: true,
      boundaryEvent: boundaryEvent,
    );
  }

  SyntheticCarrier _chatMessageToSyntheticCarrier(ChatMessage m) {
    switch (m.role) {
      case MessageRole.system:
        return SyntheticCarrier.system(m.text);
      case MessageRole.user:
        return SyntheticCarrier.user(m.text);
      case MessageRole.assistant:
        // Runtime user-context messages never include assistant role.
        throw StateError(
          'assistant role unexpected in runtimeUserContextMessages',
        );
    }
  }

  Future<SessionContextBuildResult> buildPlannerContextState({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) =>
      _buildContextState(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: currentTurnTranscript,
        config: config,
        limits: limits,
      );

  /// Estimates the visible window from persisted context and local model facts.
  /// Inspection does not compact, recall memory, or refresh provider metadata.
  Future<SessionContextBuildResult> buildInspectionContextState({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    required List<ChatTurn> turns,
  }) =>
      _buildContextState(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: currentTurnTranscript,
        config: config,
        limits: const AgentLoopLimits(),
        inspectionTurns: turns,
      );

  Future<SessionContextBuildResult> _buildContextState({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    required AgentLoopLimits limits,
    List<ChatTurn>? inspectionTurns,
    bool includePlannerClocks = false,
  }) async {
    final inspecting = inspectionTurns != null;
    final snapshot = await _snapshotRepository.getLatestByGroup(groupId);
    final currentTurn = inspectionTurns == null
        ? await _chatTurnRepository.getTurn(currentTurnId)
        : inspectionTurns.where((turn) => turn.id == currentTurnId).firstOrNull;
    final runtimeConfig = inspecting
        ? config.runtimeConfigOverride
        : await _resolveRuntimeConfig(groupId);
    final persistedModelName =
        inspecting ? currentTurn?.modelName?.trim() : null;
    final modelName = runtimeConfig?.model.trim().isNotEmpty == true
        ? runtimeConfig!.model.trim()
        : persistedModelName != null && persistedModelName.isNotEmpty
            ? persistedModelName
            : _chatService.getModelName(config);
    final resolvedBudget = switch (runtimeConfig) {
      null => _tokenBudgetService.resolveBudgetForModelName(modelName),
      final runtime when inspecting =>
        _tokenBudgetService.readCachedBudgetForRuntime(runtime),
      final runtime =>
        _tokenBudgetService.resolveCachedBudgetForRuntime(runtime),
    };
    final profile = resolvedBudget.policy;
    final compactionConfig = profile.compactionConfig;

    final allTurns =
        inspectionTurns ?? await _chatTurnRepository.getTurnsByGroup(groupId);
    final historyTurns = allTurns.where((turn) {
      final turnId = turn.id;
      if (turnId == null || turnId >= currentTurnId) {
        return false;
      }
      if (snapshot != null && turnId <= snapshot.coveredUntilTurnId) {
        return false;
      }
      return turn.status == ChatTurnStatus.completed ||
          InterruptedTurnContext.supports(turn);
    }).toList(growable: false);

    // Read backwards until we have enough nonempty, projected turns. A
    // status-only turn must not evict a real question from the recent window.
    final window = compactionConfig.defaultRecentCompletedTurns;
    final historySegments = <SessionContextTurnSegment>[];
    var start = historyTurns.length;
    while (start > 0 && historySegments.length < window) {
      final end = start;
      start = (end - window).clamp(0, end);
      historySegments.insertAll(
          0,
          await _loadSegments(
            groupId,
            historyTurns.sublist(start, end),
            config.promptLocale,
            includePlannerClocks: includePlannerClocks,
          ));
    }
    final filteredCurrentTurnTranscript = _filterCurrentTurnTranscript(
      snapshot: snapshot,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
    );
    final runtimeSnapshot = await _runtimeUserContextService.buildSnapshot(
      groupId: groupId,
      locale: config.promptLocale,
      inspection: inspecting,
    );
    final userContextMessages = _userContextMessageBuilder.buildPrefixMessages(
        snapshot: runtimeSnapshot);
    final currentClock = includePlannerClocks
        ? _userContextMessageBuilder.buildClockReminder(
            snapshot: runtimeSnapshot, locale: config.promptLocale)
        : null;
    final clockSamples = currentClock == null
        ? const <PlannerClockSample>[]
        : _clockSamplesForPrompt(groupId, currentTurnId,
            filteredCurrentTurnTranscript, currentClock);
    Future<ChatMessage?> buildLiveReminder() async =>
        _userContextMessageBuilder.buildLiveReminder(
          memory: inspecting
              ? null
              : await config.memory
                  ?.runtimeContext(filteredCurrentTurnTranscript),
          snapshot: runtimeSnapshot,
          includeClock: currentClock == null ||
              clockSamples.lastOrNull?.text != currentClock,
        );
    var liveRuntimeReminder = await buildLiveReminder();
    final currentItems = <ModelContextItem>[
      ..._contextProjector.projectMessagesToContextItems(
        _extractWorkspaceReminderMessages(currentTurn),
      ),
      ..._contextProjector.projectEventsToContextItems(
        filteredCurrentTurnTranscript,
      ),
    ];
    // A summary can contain a draft answer. Keep its delivery status outside
    // the stored summary so that later user turns never inherit this request.
    final previous = allTurns
        .where((turn) => turn.id != null && turn.id! < currentTurnId)
        .lastOrNull;
    final continuing = snapshot?.coveredUntilEventId != null &&
        previous?.id == snapshot?.coveredUntilTurnId &&
        previous?.stopReason == 'auto_compacted_continue' &&
        previous?.userInput == currentTurn?.userInput &&
        !filteredCurrentTurnTranscript.any(
          (event) => event.eventType == ChatEventType.userMessage,
        );
    final reminder = continuing
        ? ChatMessage(
            role: MessageRole.user,
            status: MessageStatus.completed,
            text:
                _continuationText(currentTurn!.userInput, config.promptLocale),
          )
        : null;
    // Keep changing counts with the runtime context after the tool results.
    // System carriers can be hoisted into the stable prefix by adapters.
    final progress = webLookupReminder(
        filteredCurrentTurnTranscript, config.promptLocale,
        budget:
            WebLookupBudget.from(currentTurn, currentTurnTranscript, limits));
    final repeats =
        repeatToolReminder(filteredCurrentTurnTranscript, config.promptLocale);
    final guidance = [progress, repeats].whereType<String>().join('\n');
    final toolReminder = guidance.isEmpty
        ? null
        : ChatMessage(
            role: MessageRole.user,
            status: MessageStatus.completed,
            text: guidance,
          );
    final normalizedCurrentMessages = [
      if (reminder != null) reminder,
      ..._contextProjector.encodeContextItems(currentItems),
      if (toolReminder != null) toolReminder,
    ];
    final resolvedSystemPrompt = _resolveSystemPrompt(config);
    final systemPromptTokens =
        _tokenBudgetService.estimateTextTokens(resolvedSystemPrompt);
    int estimateRuntimeUserContextTokens() =>
        _tokenBudgetService.estimateMessagesTokens([
          ...userContextMessages,
          if (liveRuntimeReminder case final reminder?) reminder,
        ]) +
        clockSamples.fold<int>(
            0,
            (total, sample) =>
                total + _tokenBudgetService.estimateTextTokens(sample.text));
    var runtimeUserContextTokens = estimateRuntimeUserContextTokens();
    int fixedPrefixTokens() => systemPromptTokens + runtimeUserContextTokens;
    final currentTurnTokens =
        _tokenBudgetService.estimateMessagesTokens(normalizedCurrentMessages);

    var activeSummary = snapshot;
    final prefixBudget =
        _tokenBudgetService.evaluatePlannerBudgetForResolvedBudget(
      resolvedBudget: resolvedBudget,
      fixedPrefixTokens: fixedPrefixTokens(),
      summaryTokens: _resolveSnapshotTokens(activeSummary),
      recentTurnsTokens: 0,
      currentTurnTokens: currentTurnTokens,
    );
    var recentSegments = _selectRecentCompletedTurns(
      historySegments: historySegments,
      prefix: prefixBudget,
      compactionConfig: compactionConfig,
    );
    var didCompactHistory = false;
    var deferActiveCompaction = false;

    var budget = _tokenBudgetService.evaluatePlannerBudgetForResolvedBudget(
      resolvedBudget: resolvedBudget,
      fixedPrefixTokens: fixedPrefixTokens(),
      summaryTokens: _resolveSnapshotTokens(activeSummary),
      recentTurnsTokens: _estimateSegmentsTokens(recentSegments),
      currentTurnTokens: currentTurnTokens,
    );

    if (!inspecting && budget.shouldCompact) {
      // Compaction must cover all older completed turns after the snapshot.
      if (start > 0) {
        historySegments.insertAll(
          0,
          await _loadSegments(
            groupId,
            historyTurns.sublist(0, start),
            config.promptLocale,
            includePlannerClocks: includePlannerClocks,
          ),
        );
      }
      final compactionResult = await _compactHistory(
        groupId: groupId,
        config: config,
        existingSnapshot: activeSummary,
        historySegments: historySegments,
        initialRecentSegments: recentSegments,
        resolvedBudget: resolvedBudget,
        fixedPrefixTokens: fixedPrefixTokens(),
        currentTurnTokens: currentTurnTokens,
        compactionConfig: compactionConfig,
      );
      if (compactionResult != null) {
        activeSummary = compactionResult.snapshot;
        recentSegments = compactionResult.recentSegments;
        didCompactHistory = compactionResult.didCompactHistory;
      } else if (budget.totalInputTokens < budget.effectiveInputBudget) {
        // Keep the original window. Do not retry a failed optional summary
        // immediately with even more data or advance the snapshot boundary.
        deferActiveCompaction = true;
      } else {
        // Active compaction is necessary. Include the full uncovered prefix
        // so that persisting a new boundary cannot skip unprocessed history.
        recentSegments = historySegments;
      }
      // Summarization may outlive consent or the selected notes. Revalidate
      // cached selections without another side request or history query.
      if (config.memory != null) {
        liveRuntimeReminder = await buildLiveReminder();
        runtimeUserContextTokens = estimateRuntimeUserContextTokens();
      }
      budget = _tokenBudgetService.evaluatePlannerBudgetForResolvedBudget(
        resolvedBudget: resolvedBudget,
        fixedPrefixTokens: fixedPrefixTokens(),
        summaryTokens: _resolveSnapshotTokens(activeSummary),
        recentTurnsTokens: _estimateSegmentsTokens(recentSegments),
        currentTurnTokens: currentTurnTokens,
      );
    }

    String? historyReminder;
    // A successful roll-up has already covered the entire excluded prefix.
    // Do not invite an extra lookup for an empty turn or a covered snapshot.
    if (!didCompactHistory &&
        recentSegments.isNotEmpty &&
        (start > 0 || historySegments.length > recentSegments.length)) {
      final hint = _userContextMessageBuilder.historyWindowReminder(
        recentSegments.first.turnId,
        config.promptLocale,
      );
      if (budget.totalInputTokens +
              _tokenBudgetService.estimateTextTokens(hint) <
          budget.autoCompactTriggerTokens) {
        historyReminder = hint;
      }
    }

    return SessionContextBuildResult(
      modelName: modelName,
      resolvedBudget: resolvedBudget,
      resolvedSystemPrompt: resolvedSystemPrompt,
      systemPromptTokens: systemPromptTokens,
      runtimeUserContextMessages: userContextMessages,
      liveRuntimeReminder: liveRuntimeReminder,
      plannerClockSamples: clockSamples,
      runtimeUserContextTokens: runtimeUserContextTokens,
      activeSnapshot: activeSummary,
      continuationReminder: reminder,
      toolReminder: toolReminder,
      recentSegments: recentSegments,
      currentTurnMessages: normalizedCurrentMessages,
      budgetEvaluation: budget,
      didCompactHistory: didCompactHistory,
      deferActiveCompaction: deferActiveCompaction,
      historyReminder: historyReminder,
    );
  }

  List<PlannerClockSample> _clockSamplesForPrompt(
    int groupId,
    int turnId,
    List<ChatEvent> transcript,
    String currentClock,
  ) {
    final sequences = {for (final event in transcript) event.sequence};
    final retained = [
      for (final sample
          in _plannerClocks[(groupId, turnId)] ?? const <PlannerClockSample>[])
        if (sequences.contains(sample.afterSequence)) sample,
    ];
    final last = retained.lastOrNull;
    if (last?.text == currentClock) return retained;

    // Planning runs after executing a whole tool batch. A newer native
    // assistant call without a receipt must never get a reminder in its gap.
    final boundary = transcript.reversed
        .where((event) => switch (event.eventType) {
              ChatEventType.assistantTurnSnapshot => true,
              ChatEventType.userMessage => event.userMessageKind !=
                      ChatEventUserMessageKind.systemReminder &&
                  ((event.content ?? '').trim().isNotEmpty ||
                      _attachmentsFromEvent(event).isNotEmpty),
              ChatEventType.toolResult ||
              ChatEventType.toolError ||
              ChatEventType.userInteractionResult =>
                switch (event.payloadJson?['providerCallId']) {
                  final String id => id.trim().isNotEmpty,
                  _ => false,
                },
              _ => false,
            })
        .firstOrNull;
    if (boundary == null ||
        boundary.eventType == ChatEventType.assistantTurnSnapshot) {
      return retained;
    }
    if (last?.afterSequence == boundary.sequence) retained.removeLast();
    if (retained.length < _plannerClocksPerTurn) {
      retained.add((afterSequence: boundary.sequence, text: currentClock));
    }
    return retained;
  }

  String _continuationText(String input, PromptLocale locale) {
    final chinese = locale == PromptLocale.chinese;
    final request = input.trim();
    final text = StringBuffer();
    // Short requests are already carried in the snapshot. For larger inputs
    // preserve both ends, since the task can precede or follow the material.
    if (request.length > 1024) {
      final runes = request.runes;
      final first = String.fromCharCodes(runes.take(256));
      final last = String.fromCharCodes(runes.skip(runes.length - 256));
      text.writeln(chinese
          ? '原始用户请求的首尾节选（仅供参考，后续要求优先）'
          : 'Excerpts from the original user request (reference only, later instructions take precedence)');
      text.writeln(first);
      text.writeln(chinese ? '…[中间内容已省略]…' : '…[middle omitted]…');
      text.writeln(last);
    }
    text.write(chinese
        ? '请继续本轮尚未交付的任务。以上是内部进度摘要，用户看不到。结合最新要求和已有结果，'
            '信息足够时直接用用户要求的语言和形式交付答案，否则只继续未完成的工作。'
        : 'Continue the unfinished request. The preceding internal summary '
            'has not been shown to the user. Use the latest instructions and '
            'results to answer the user directly in the requested language '
            'and format if ready. Otherwise continue only the remaining work.');
    return text.toString();
  }

  Future<List<SessionContextTurnSegment>> _loadSegments(
    int groupId,
    List<ChatTurn> turns,
    PromptLocale locale, {
    bool includePlannerClocks = false,
  }) async {
    final events = await _loadHistoryEventsByTurn(
      groupId: groupId,
      allowedTurnIds: turns.map((turn) => turn.id!).toSet(),
    );
    return _buildHistorySegments(
      historyTurns: turns,
      groupedEvents: events,
      locale: locale,
      includePlannerClocks: includePlannerClocks,
    );
  }

  Future<Map<int, List<ChatEvent>>> _loadHistoryEventsByTurn({
    required int groupId,
    required Set<int> allowedTurnIds,
  }) async {
    if (allowedTurnIds.isEmpty) {
      return const {};
    }
    final events =
        await _chatEventRepository.listEventsForTurns(groupId, allowedTurnIds);
    final grouped = <int, List<ChatEvent>>{};
    for (final event in events) {
      if (!allowedTurnIds.contains(event.turnId)) {
        continue;
      }
      grouped.putIfAbsent(event.turnId, () => <ChatEvent>[]).add(event);
    }
    return grouped;
  }

  List<SessionContextTurnSegment> _buildHistorySegments({
    required List<ChatTurn> historyTurns,
    required Map<int, List<ChatEvent>> groupedEvents,
    PromptLocale locale = PromptLocale.english,
    bool includePlannerClocks = false,
  }) {
    final projected = <SessionContextTurnSegment>[];
    for (final turn in historyTurns) {
      final turnId = turn.id;
      if (turnId == null) {
        continue;
      }
      final events = groupedEvents[turnId] ?? const <ChatEvent>[];
      if (InterruptedTurnContext.supports(turn)) {
        final text = InterruptedTurnContext(_contextProjector)
            .build(turn, events, locale);
        if (text == null) continue;
        final carriers = [SyntheticCarrier.user(text)];
        projected.add(SessionContextTurnSegment(
          turnId: turnId,
          messages: [
            ChatMessage(
                text: text,
                role: MessageRole.user,
                timestamp: turn.updatedAt,
                status: MessageStatus.completed)
          ],
          carriers: carriers,
          estimatedTokens: _tokenBudgetService.estimateCarriersTokens(carriers),
        ));
        continue;
      }
      final messages = _projectHistoryMessages(events);
      final carriers = transcriptCarriers(
        events,
        toolResultContextProjector: _toolResultContextProjector,
        pastTaskSkillReceipts: true,
        clockSamples: includePlannerClocks
            ? _plannerClocks[(turn.groupId, turnId)] ?? const []
            : const [],
      );
      if (messages.isEmpty && carriers.isEmpty) {
        continue;
      }
      // Prefer carrier tokens when present (closer to wire reality);
      // fall back to legacy ChatMessage estimation for empty-snapshot turns.
      final tokens = carriers.isNotEmpty
          ? _tokenBudgetService.estimateCarriersTokens(carriers)
          : _tokenBudgetService.estimateMessagesTokens(messages);
      projected.add(
        SessionContextTurnSegment(
          turnId: turnId,
          messages: messages,
          carriers: carriers,
          estimatedTokens: tokens,
          deliveredAnswer: events.reversed
              .where((event) => event.eventType == ChatEventType.finalAnswer)
              .firstOrNull,
        ),
      );
    }
    return projected;
  }

  /// Project one transcript for both normal planning and history-free runs.
  ///   • `userMessage`            → SyntheticCarrier(user)
  ///   • `assistantTurnSnapshot`  → RawAssistantCarrier
  ///   • `userInteractionResult`  → SyntheticCarrier(toolResult)  *if* providerCallId
  ///   • `toolResult` / `toolError` → SyntheticCarrier(toolResult) *if* providerCallId
  ///   • Everything else (fragmented assistant events) → skip
  static List<PlannerContextCarrier> transcriptCarriers(
    List<ChatEvent> events, {
    ToolResultContextProjector toolResultContextProjector =
        const ToolResultContextProjector(),
    bool pastTaskSkillReceipts = false,
    List<PlannerClockSample> clockSamples = const [],
  }) {
    final carriers = <PlannerContextCarrier>[];
    final clocks = {
      for (final sample in clockSamples) sample.afterSequence: sample.text
    };
    for (final event in events) {
      final skillReceipt =
          pastTaskSkillReceipts ? SkillInvocationGuard.summaryLabel(event) : null;
      switch (event.eventType) {
        case ChatEventType.userMessage:
          final text = skillReceipt ?? (event.content ?? '').trim();
          final attachments = _attachmentsFromEvent(event);
          if (text.isNotEmpty || attachments.isNotEmpty) {
            carriers.add(
              SyntheticCarrier.user(
                DocumentInput.context(text, attachments),
                attachments: attachments
                    .where((a) => a.kind == ChatAttachmentKind.image)
                    .toList(growable: false),
              ),
            );
          }

        case ChatEventType.assistantTurnSnapshot:
          final payload = event.payloadJson;
          if (payload == null) break;
          final apiStyleName = payload['apiStyle']?.toString();
          final raw = payload['rawAssistantMessage'];
          if (apiStyleName == null || raw is! Map) break;
          final style = ChatTurnProviderStyle.values.firstWhere(
            (e) => e.name == apiStyleName,
            orElse: () => throw StateError(
              'unknown apiStyle in assistantTurnSnapshot: $apiStyleName',
            ),
          );
          carriers.add(
            RawAssistantCarrier(
              apiStyle: style,
              rawJson: Map<String, dynamic>.from(raw),
            ),
          );

        case ChatEventType.assistantPlannerMessage:
          break;

        case ChatEventType.toolResult:
        case ChatEventType.toolError:
        case ChatEventType.userInteractionResult:
          final providerCallId =
              event.payloadJson?['providerCallId']?.toString().trim();
          final content = skillReceipt ??
              _toolResultCarrierContent(event, toolResultContextProjector);
          if (providerCallId == null ||
              providerCallId.isEmpty ||
              content.isEmpty) {
            break;
          }
          carriers.add(
            SyntheticCarrier.toolResult(
              toolCallId: providerCallId,
              content: content,
            ),
          );

        case ChatEventType.contextCompacted:
          break;

        // UI-only events: skip from LLM round-trip.
        case ChatEventType.assistantTextDelta:
        case ChatEventType.assistantTextFinal:
        case ChatEventType.assistantReasoningDelta:
        case ChatEventType.assistantToolCall:
        case ChatEventType.assistantToolConfirmation:
        case ChatEventType.assistantQuestionPrompt:
        case ChatEventType.toolExecutionStarted:
        case ChatEventType.turnStatus:
        case ChatEventType.finalAnswer:
        case ChatEventType.error:
          break;
      }
      if (clocks[event.sequence] case final sample?) {
        carriers.add(SyntheticCarrier.user(sample));
      }
    }
    return carriers;
  }

  List<ChatEvent> _filterCurrentTurnTranscript({
    required SessionContextSnapshot? snapshot,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
  }) {
    if (snapshot == null) {
      return currentTurnTranscript;
    }
    if (snapshot.coveredUntilTurnId != currentTurnId) {
      return currentTurnTranscript;
    }
    final coveredUntilEventId = snapshot.coveredUntilEventId;
    if (coveredUntilEventId == null) {
      return currentTurnTranscript;
    }
    return currentTurnTranscript
        .where((event) => (event.id ?? event.sequence) > coveredUntilEventId)
        .toList(growable: false);
  }

  List<PlannerContextCarrier> _attachmentReminderCarriers(
    List<ChatEvent> events,
  ) {
    final imageAttachments = events
        .where((event) => event.eventType == ChatEventType.userMessage)
        .expand(_attachmentsFromEvent)
        .where((attachment) => attachment.kind == ChatAttachmentKind.image)
        .toList(growable: false);
    if (imageAttachments.isEmpty) {
      return const <PlannerContextCarrier>[];
    }
    final count = imageAttachments.length;
    final noun = count == 1 ? 'attachment' : 'attachments';
    return <PlannerContextCarrier>[
      SyntheticCarrier.system(
        '<system-reminder>\n'
        'The user sent $count image $noun in this turn. '
        'Treat those image attachments as part of the current user input even if the text message is empty. '
        'Do not say that no image was provided.\n'
        '</system-reminder>',
      ),
    ];
  }

  List<ChatMessage> _buildActiveTurnCompactionMessages({
    required List<SessionContextTurnSegment> recentSegments,
    required List<ChatEvent> compactedEvents,
  }) {
    return <ChatMessage>[
      ...recentSegments.expand((segment) => segment._summaryMessages),
      ..._projectHistoryMessages(compactedEvents),
    ];
  }

  List<ChatMessage> _projectHistoryMessages(List<ChatEvent> events) =>
      _contextProjector.encodeContextItems([
        for (final event in events)
          if (SkillInvocationGuard.summaryLabel(event) case final label?)
            ModelContextItem.systemMessage(label, timestamp: event.createdAt)
          else if (_contextProjector.projectEventToContextItem(event)
              case final item?)
            item,
      ]);

  static List<ChatAttachment> _attachmentsFromEvent(ChatEvent event) {
    final raw = event.payloadJson?['attachments'];
    if (raw is! List) {
      return const <ChatAttachment>[];
    }
    return raw
        .whereType<Map>()
        .map((item) => ChatAttachment.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  static String _toolResultCarrierContent(
    ChatEvent event,
    ToolResultContextProjector projector,
  ) {
    final payload = event.payloadJson;
    if (payload != null &&
        (event.eventType == ChatEventType.toolResult ||
            event.eventType == ChatEventType.toolError)) {
      final result = ToolResult.fromJson(payload);
      final projected = projector.projectToContextText(result)?.trim();
      if (projected != null && projected.isNotEmpty) {
        return projected;
      }
      return _emptyToolResultContent(result);
    }
    return (event.content ?? '').trim();
  }

  static String _emptyToolResultContent(ToolResult result) {
    final toolName =
        result.toolName.trim().isEmpty ? 'tool' : result.toolName.trim();
    if (result.status == ToolExecutionStatus.failure) {
      final error = result.errorMessage?.trim();
      return error == null || error.isEmpty
          ? '$toolName failed without a structured error.'
          : '$toolName failed: $error';
    }
    return '$toolName completed with empty result.';
  }

  List<SessionContextTurnSegment> _selectRecentCompletedTurns({
    required List<SessionContextTurnSegment> historySegments,
    required SessionPlannerBudgetEvaluation prefix,
    required ContextCompactionConfig compactionConfig,
  }) {
    final maxHistory =
        (prefix.effectiveInputBudget * compactionConfig.recentTurnsMaxRatio)
            .floor();
    final headroom = prefix.autoCompactTriggerTokens - prefix.totalInputTokens;
    final selected = <SessionContextTurnSegment>[];
    var tokens = 0;
    for (final segment in historySegments.reversed) {
      if (selected.length >= compactionConfig.defaultRecentCompletedTurns) {
        break;
      }
      final next = tokens + segment.estimatedTokens;
      if (selected.length >= compactionConfig.minRecentCompletedTurns &&
          next > maxHistory) {
        break;
      }
      // Only extend a contiguous text window. Image costs are not included
      // in the text estimate and reopening old media can trigger file I/O.
      if (selected.length >= ContextCompactionConfig.baselineTurns &&
          (next >= headroom ||
              segment.carriers
                  .whereType<SyntheticCarrier>()
                  .any((carrier) => carrier.attachments.isNotEmpty))) {
        break;
      }
      selected.add(segment);
      tokens = next;
    }
    return selected.reversed.toList(growable: false);
  }

  Future<_CompactionResult?> _compactHistory({
    required int groupId,
    required ChatConfig config,
    required SessionContextSnapshot? existingSnapshot,
    required List<SessionContextTurnSegment> historySegments,
    required List<SessionContextTurnSegment> initialRecentSegments,
    required ResolvedModelBudget resolvedBudget,
    required int fixedPrefixTokens,
    required int currentTurnTokens,
    required ContextCompactionConfig compactionConfig,
  }) async {
    final targetHistoryTokens = (resolvedBudget.policy.usableInputBudget *
            compactionConfig.postCompressionHistoryRatio)
        .floor();
    final recentSegments = initialRecentSegments.toList(growable: true);
    final compactedSegments = historySegments
        .take(historySegments.length - recentSegments.length)
        .toList(growable: true);

    SessionContextSnapshot? activeSnapshot = existingSnapshot;

    while (recentSegments.length > compactionConfig.minRecentCompletedTurns &&
        _resolveSnapshotTokens(activeSnapshot) +
                _estimateSegmentsTokens(recentSegments) >
            targetHistoryTokens) {
      compactedSegments.add(recentSegments.removeAt(0));
    }

    if (compactedSegments.isNotEmpty) {
      activeSnapshot = await _rollSummaryForward(
        groupId: groupId,
        config: config,
        existingSnapshot: existingSnapshot,
        compactedSegments: compactedSegments,
      );
      if (activeSnapshot == null) {
        Logger.w(
          _tag,
          'summary compaction skipped because summary generation failed',
        );
        return null;
      }
      await _persistContextCompactedBoundary(
        groupId: groupId,
        turnId: compactedSegments.last.turnId,
      );
    }

    return _CompactionResult(
      snapshot: activeSnapshot,
      recentSegments: recentSegments.toList(growable: false),
      didCompactHistory: compactedSegments.isNotEmpty,
    );
  }

  Future<LLMConfig?> _resolveRuntimeConfig(int groupId) async {
    final runtimeConfigRepository = _runtimeConfigRepository;
    final runtimeConfigResolver = _runtimeConfigResolver;
    if (runtimeConfigRepository != null && runtimeConfigResolver != null) {
      try {
        final runtime = await runtimeConfigRepository.getByGroup(groupId);
        if (runtime != null) {
          return await runtimeConfigResolver.resolve(runtime);
        }
      } catch (_) {}
    }
    final repository = _settingsRepository;
    if (repository == null) {
      return null;
    }
    try {
      return await repository.getLlmConfig();
    } catch (_) {
      return null;
    }
  }

  Future<ChatConfig?> _summaryConfigFor(int groupId, ChatConfig? config) async {
    // Active runs own their binding even if settings change mid-request.
    if (config?.sideRuntimeConfigOverride != null ||
        config?.runtimeConfigOverride != null) {
      return config;
    }
    // Manual compaction can lack an execution configuration.
    // A broken binding must not send history to a different provider.
    final runtime = await _runtimeConfigRepository?.getByGroup(groupId);
    if (runtime == null) return config;
    final resolver = _runtimeConfigResolver;
    if (runtime.groupId != groupId || resolver == null) {
      throw StateError('session_summary_binding_unavailable');
    }
    return ChatConfig(
      systemPrompt: '',
      sideRuntimeConfigOverride:
          await resolver.resolve(runtime, slot: SessionRuntimeSlot.side),
    );
  }

  Future<SessionContextSnapshot?> _rollSummaryForward({
    required int groupId,
    ChatConfig? config,
    required SessionContextSnapshot? existingSnapshot,
    required List<SessionContextTurnSegment> compactedSegments,
  }) async {
    try {
      final summary = await _summaryService.summarizeHistory(
        previousSummary: existingSnapshot?.summaryText,
        config: await _summaryConfigFor(groupId, config),
        historicalMessages: compactedSegments
            .expand((segment) => segment._summaryMessages)
            .toList(),
      );
      final snapshot = SessionContextSnapshot(
        groupId: groupId,
        summaryText: summary.summaryText,
        coveredUntilTurnId: compactedSegments.last.turnId,
        estimatedTokens: summary.estimatedTokens,
      );
      await _snapshotRepository.upsertLatest(snapshot);
      return snapshot;
    } catch (error) {
      Logger.w(
        _tag,
        'failed to roll summary forward: $error',
      );
      return null;
    }
  }

  Future<ChatEvent> _persistContextCompactedBoundary({
    required int groupId,
    required int turnId,
  }) async {
    const boundaryText = '已压缩历史上下文';
    final event = await _chatEventRepository.appendContextCompacted(
      turnId: turnId,
      groupId: groupId,
      content: boundaryText,
    );
    await _chatStorage.insertMessage(
      ChatMessage(
        text: boundaryText,
        role: MessageRole.system,
        status: MessageStatus.completed,
        contentType: MessageContentType.contextBoundary,
      ),
      groupId,
    );
    return event;
  }

  int _estimateSegmentsTokens(Iterable<SessionContextTurnSegment> segments) {
    return segments.fold<int>(0, (total, item) => total + item.estimatedTokens);
  }

  int _resolveSnapshotTokens(SessionContextSnapshot? snapshot) {
    if (snapshot == null) {
      return 0;
    }
    if (snapshot.estimatedTokens > 0) {
      return snapshot.estimatedTokens;
    }
    return _tokenBudgetService.estimateTextTokens(snapshot.summaryText);
  }

  String _resolveSystemPrompt(ChatConfig config) {
    final parts = <String>[
      config.systemPrompt.trim(),
      config.userSystemPrompt.trim(),
    ].where((part) => part.isNotEmpty).toList(growable: false);
    return parts.join('\n');
  }

  List<ChatMessage> _extractWorkspaceReminderMessages(ChatTurn? turn) {
    final runtimeContext =
        turn?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    if (runtimeContext is! Map) {
      return const <ChatMessage>[];
    }
    final workspaceReminder =
        runtimeContext[SessionRuntimeMarkerService.workspaceChangeReminderKey];
    return [
      if (workspaceReminder is String && workspaceReminder.trim().isNotEmpty)
        ChatMessage(
          text: workspaceReminder,
          role: MessageRole.user,
          status: MessageStatus.completed,
        ),
    ];
  }
}

class _CompactionResult {
  final SessionContextSnapshot? snapshot;
  final List<SessionContextTurnSegment> recentSegments;
  final bool didCompactHistory;

  const _CompactionResult({
    required this.snapshot,
    required this.recentSegments,
    required this.didCompactHistory,
  });
}
