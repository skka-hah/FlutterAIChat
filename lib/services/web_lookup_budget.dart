import '../models/agent/agent_loop_limits.dart';
import '../models/agent/model_tool_call.dart';
import '../models/agent/model_turn_decision.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/tool/tool_invocation.dart';
import 'session_runtime_marker_service.dart';
import 'turn_delivery.dart';

/// A bounded allowance for web retrieval, independent of the main turn's
/// lifetime and any user interaction. One parallel decision spends one round.
class WebLookupBudget {
  /// Continuation-only counters. Current events are never counted twice.
  static const runtimeKey = 'web_lookup_progress';

  /// Machine-readable outcome for a provider call that was never run.
  static const skipReason = 'web_lookup_budget_exhausted';

  /// Only these read-only tools share the allowance.
  static bool covers(String name) =>
      name == 'web_search' || name == 'fetch_webpage';

  static bool _coversCall(ModelToolCall call) {
    final name = call.toolName.trim();
    if (covers(name)) return true;
    if (name == 'call_tool') {
      final target = call.arguments['name'];
      if (target is String && covers(target.trim())) {
        return true;
      }
    }
    return false;
  }

  /// Decisions with at least one actual web execution since the last input.
  final int used;

  /// Whether the planner requested in-depth coverage on an admitted lookup.
  final bool extended;

  /// True after the provider proposed a disabled tool without making progress.
  final bool refused;

  /// Selected ceiling, including the parallel decision currently being planned.
  final int limit;

  const WebLookupBudget._(this.used, this.extended, this.refused, this.limit);

  /// Reconstruct from host events so retries, permission resumes and model
  /// proposals that never ran cannot spend or extend the allowance.
  factory WebLookupBudget.from(
      ChatTurn? turn, List<ChatEvent> events, AgentLoopLimits limits) {
    final runtime =
        turn?.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    final saved = runtime is Map ? runtime[runtimeKey] : null;
    var rounds =
        saved is Map && saved['used'] is int ? saved['used'] as int : 0;
    var extended = saved is Map && saved['extended'] == true;
    var refused = saved is Map && saved['refused'] == true;
    var counted = false;
    for (final event in events) {
      final data = event.payloadJson;
      switch (event.eventType) {
        case ChatEventType.userMessage:
          if (event.userMessageKind == ChatEventUserMessageKind.followUp ||
              (data?['dispatchMode'] == 'steer' &&
                  event.userMessageKind !=
                      ChatEventUserMessageKind.systemReminder)) {
            rounds = 0;
            counted = false;
            extended = false;
            refused = false;
          }
        case ChatEventType.turnStatus:
          // The harness publishes a status once before starting a batch,
          // including when the provider has no native assistant snapshot.
          counted = false;
          if (event.content == skipReason) refused = true;
        case ChatEventType.toolExecutionStarted:
          if (data?['status'] != ToolInvocationStatus.running.name) continue;
          refused = false;
          final name = data?['toolName'];
          if (name is! String || !covers(name)) continue;
          if (!counted) rounds++;
          counted = true;
          final arguments = data?['arguments'];
          if (arguments is Map && arguments['extendedResearch'] == true) {
            extended = true;
          }
        default:
          break;
      }
    }
    return WebLookupBudget._(
        rounds,
        extended,
        refused,
        extended
            ? limits.maxExtendedWebLookupRounds
            : limits.maxWebLookupRounds);
  }

  /// Remaining decision rounds. Reaching zero still permits a final answer.
  int get remaining => (limit - used).clamp(0, limit);

  /// Compact only host-owned counts, never tool text or instruction content.
  Map<String, dynamic> toContinuation() => {
        'used': used,
        'extended': extended,
        'refused': refused,
      };

  /// Enforce availability even if a provider emits a stale call. Preserve
  /// the raw snapshot, per-call outcomes and unrelated authorized actions.
  ModelTurnDecision enforce(ModelTurnDecision decision) {
    if (remaining > 0 || !decision.toolCalls.any(_coversCall)) {
      return decision;
    }
    final skipped = [
      ...decision.skippedToolCalls,
      for (final call in decision.toolCalls)
        if (_coversCall(call)) (call: call, reason: skipReason),
    ]..sort((a, b) => a.call.sequence.compareTo(b.call.sequence));
    final retained = decision.toolCalls
        .where((call) => !_coversCall(call))
        .map(TurnDelivery.withoutDeliveryFlag)
        .toList();
    if (retained.isEmpty && refused) {
      // One correction attempt was already made with the skipped receipts.
      // Never pass pre-tool narration off as the completed answer.
      return decision.copyWith(
        toolCalls: const [],
        skippedToolCalls: skipped,
        diagnosticCode: 'planner_unsupported_tool',
        assistantMessage: '本轮网页查证已结束，模型仍在请求联网，未能整理出答复。',
        isTerminal: true,
      );
    }
    return decision.copyWith(
        toolCalls: retained, skippedToolCalls: skipped, isTerminal: false);
  }
}
