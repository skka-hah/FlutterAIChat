import 'dart:collection';

import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/services/chat_service.dart';

/// Recorded invocation of [BaseLLM.planTurnDecision].
class RecordedPlanDecisionCall {
  const RecordedPlanDecisionCall({
    required this.carriers,
    required this.activeApiStyle,
    required this.currentTurnRunning,
    required this.config,
    required this.availableTools,
    required this.onRetryScheduled,
  });

  final List<PlannerContextCarrier> carriers;
  final ChatTurnProviderStyle activeApiStyle;
  final bool currentTurnRunning;
  final ChatConfig config;
  final List<PlannerToolOption> availableTools;
  final void Function(LlmRetryProgress progress)? onRetryScheduled;
}

/// Recorded invocation of [BaseLLM.summarizeConversation] or
/// [RuntimeConfigurableBaseLlm.summarizeConversationWithConfig].
class RecordedSummarizeCall {
  const RecordedSummarizeCall({
    required this.messages,
    this.config,
  });

  final List<ChatMessage> messages;
  final ChatConfig? config;
}

/// Recorded invocation of [BaseLLM.processWebpageContent] or
/// [RuntimeConfigurableBaseLlm.processWebpageContentWithConfig].
class RecordedWebpageCall {
  const RecordedWebpageCall({
    required this.webpageContent,
    required this.prompt,
    this.config,
  });

  final String webpageContent;
  final String prompt;
  final ChatConfig? config;
}

typedef PlanDecisionHandler = Future<ModelTurnDecision?> Function(
  RecordedPlanDecisionCall call,
);
typedef SummarizeHandler = Future<String> Function(RecordedSummarizeCall call);
typedef WebpageHandler = Future<String> Function(RecordedWebpageCall call);

/// Scriptable, recording test double for [BaseLLM] and
/// [RuntimeConfigurableBaseLlm].
class FakeBaseLLM extends BaseLLM implements RuntimeConfigurableBaseLlm {
  FakeBaseLLM({
    this.modelName = 'gpt-5.4',
    Map<String, dynamic> config = const {},
    Iterable<ModelTurnDecision?>? plannedDecisions,
    this.defaultDecision,
    this.onPlanTurnDecision,
    List<StreamingMessageEvent>? runtimeStreamEvents,
    Iterable<String>? summaries,
    this.defaultSummary = '',
    this.onSummarize,
    Iterable<String>? webpageResults,
    this.defaultWebpageResult = '',
    this.onProcessWebpage,
  })  : _config = Map<String, dynamic>.unmodifiable(config),
        _runtimeStreamEvents = runtimeStreamEvents == null
            ? const <StreamingMessageEvent>[]
            : List<StreamingMessageEvent>.unmodifiable(runtimeStreamEvents) {
    if (plannedDecisions != null) {
      for (final decision in plannedDecisions) {
        enqueueDecision(decision);
      }
    }
    if (summaries != null) {
      for (final summary in summaries) {
        enqueueSummary(summary);
      }
    }
    if (webpageResults != null) {
      for (final result in webpageResults) {
        enqueueWebpageResult(result);
      }
    }
  }

  /// Model name returned by [getModelName].
  String modelName;

  final Map<String, dynamic> _config;
  final List<StreamingMessageEvent> _runtimeStreamEvents;

  /// Fallback decision returned when the decision queue is empty and
  /// [onPlanTurnDecision] is not set.
  ModelTurnDecision? defaultDecision;

  /// Optional custom handler for [planTurnDecision]. When non-null, runs
  /// instead of dequeuing from the scripted queue.
  PlanDecisionHandler? onPlanTurnDecision;

  /// Fallback summary returned when the summary queue is empty and
  /// [onSummarize] is not set.
  String defaultSummary;

  /// Optional custom handler for [summarizeConversation] and
  /// [summarizeConversationWithConfig].
  SummarizeHandler? onSummarize;

  /// Fallback result returned when the webpage queue is empty and
  /// [onProcessWebpage] is not set.
  String defaultWebpageResult;

  /// Optional custom handler for [processWebpageContent] and
  /// [processWebpageContentWithConfig].
  WebpageHandler? onProcessWebpage;

  final Queue<PlanDecisionHandler> _decisionQueue =
      Queue<PlanDecisionHandler>();
  final Queue<SummarizeHandler> _summaryQueue = Queue<SummarizeHandler>();
  final Queue<WebpageHandler> _webpageQueue = Queue<WebpageHandler>();

  final List<RecordedPlanDecisionCall> planDecisionCalls =
      <RecordedPlanDecisionCall>[];
  final List<RecordedSummarizeCall> summarizeCalls = <RecordedSummarizeCall>[];
  final List<RecordedWebpageCall> webpageCalls = <RecordedWebpageCall>[];

  RecordedPlanDecisionCall? get lastPlanCall =>
      planDecisionCalls.isEmpty ? null : planDecisionCalls.last;

  RecordedSummarizeCall? get lastSummarizeCall =>
      summarizeCalls.isEmpty ? null : summarizeCalls.last;

  RecordedWebpageCall? get lastWebpageCall =>
      webpageCalls.isEmpty ? null : webpageCalls.last;

  /// Enqueues a single [ModelTurnDecision] (or `null`) to be returned by the
  /// next [planTurnDecision] call.
  void enqueueDecision(
    ModelTurnDecision? decision, {
    List<StreamingMessageEvent> streamEvents = const <StreamingMessageEvent>[],
  }) {
    _decisionQueue.add((call) async {
      for (final event in streamEvents) {
        call.config.onPlannerRuntimeStream?.call(event);
      }
      return decision;
    });
  }

  /// Enqueues an error to be thrown by the next [planTurnDecision] call.
  void enqueueDecisionError(Object error) {
    _decisionQueue.add((_) async => throw error);
  }

  /// Enqueues an arbitrary async handler for the next [planTurnDecision] call
  /// (useful for delays, `Completer` synchronization, or streaming deltas).
  void enqueueDecisionHandler(PlanDecisionHandler handler) {
    _decisionQueue.add(handler);
  }

  /// Enqueues a summary string for the next summarize call.
  void enqueueSummary(String summary) {
    _summaryQueue.add((_) async => summary);
  }

  /// Enqueues an error for the next summarize call.
  void enqueueSummaryError(Object error) {
    _summaryQueue.add((_) async => throw error);
  }

  /// Enqueues a custom handler for the next summarize call.
  void enqueueSummaryHandler(SummarizeHandler handler) {
    _summaryQueue.add(handler);
  }

  /// Enqueues a webpage processing result for the next webpage call.
  void enqueueWebpageResult(String result) {
    _webpageQueue.add((_) async => result);
  }

  /// Enqueues an error for the next webpage call.
  void enqueueWebpageError(Object error) {
    _webpageQueue.add((_) async => throw error);
  }

  /// Enqueues a custom handler for the next webpage call.
  void enqueueWebpageHandler(WebpageHandler handler) {
    _webpageQueue.add(handler);
  }

  @override
  Map<String, dynamic> get config => _config;

  @override
  String getModelName(ChatConfig config) => modelName;

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    final call = RecordedPlanDecisionCall(
      carriers: List<PlannerContextCarrier>.unmodifiable(carriers),
      activeApiStyle: activeApiStyle,
      currentTurnRunning: currentTurnRunning,
      config: config,
      availableTools: List<PlannerToolOption>.unmodifiable(availableTools),
      onRetryScheduled: onRetryScheduled,
    );
    planDecisionCalls.add(call);

    final handler = onPlanTurnDecision;
    if (handler != null) {
      return handler(call);
    }

    if (_decisionQueue.isNotEmpty) {
      return _decisionQueue.removeFirst()(call);
    }

    for (final event in _runtimeStreamEvents) {
      config.onPlannerRuntimeStream?.call(event);
    }
    return defaultDecision;
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) {
    return _runSummarize(
      RecordedSummarizeCall(
        messages: List<ChatMessage>.unmodifiable(messages),
      ),
    );
  }

  @override
  Future<String> summarizeConversationWithConfig(
    List<ChatMessage> messages, {
    required ChatConfig config,
  }) {
    return _runSummarize(
      RecordedSummarizeCall(
        messages: List<ChatMessage>.unmodifiable(messages),
        config: config,
      ),
    );
  }

  Future<String> _runSummarize(RecordedSummarizeCall call) async {
    summarizeCalls.add(call);
    final handler = onSummarize;
    if (handler != null) {
      return handler(call);
    }
    if (_summaryQueue.isNotEmpty) {
      return _summaryQueue.removeFirst()(call);
    }
    return defaultSummary;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) {
    return _runWebpage(
      RecordedWebpageCall(
        webpageContent: webpageContent,
        prompt: prompt,
      ),
    );
  }

  @override
  Future<String> processWebpageContentWithConfig({
    required String webpageContent,
    required String prompt,
    required ChatConfig config,
  }) {
    return _runWebpage(
      RecordedWebpageCall(
        webpageContent: webpageContent,
        prompt: prompt,
        config: config,
      ),
    );
  }

  Future<String> _runWebpage(RecordedWebpageCall call) async {
    webpageCalls.add(call);
    final handler = onProcessWebpage;
    if (handler != null) {
      return handler(call);
    }
    if (_webpageQueue.isNotEmpty) {
      return _webpageQueue.removeFirst()(call);
    }
    return defaultWebpageResult;
  }
}
