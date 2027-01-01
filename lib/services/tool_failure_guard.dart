import '../models/agent/model_tool_call.dart';
import '../models/agent/model_turn_decision.dart';
import '../models/chat_event.dart';
import '../models/chat_turn.dart';
import '../models/tool/tool_result.dart';
import '../utils/logger.dart';
import 'session_runtime_marker_service.dart';
import 'turn_delivery.dart';

/// Pauses a tool after three failed planning rounds for the same user input.
class ToolFailureGuard {
  /// Key reserved for the host's compacted-turn continuation state.
  static const runtimeKey = 'tool_failure_progress';

  /// Reason attached to proposals that are paired but never dispatched.
  static const skipReason = 'tool_failure_limit_reached';

  /// Failed turn diagnostic when a paused proposal is repeated without progress.
  static const terminalCode = 'planner_tool_failure_limit_reached';
  static const _failureLimit = 3;

  final Map<String, int> _failedRounds;
  final bool _refused;

  const ToolFailureGuard._(this._failedRounds, this._refused);

  /// Uses host receipts, so suspended and compacted turns keep their progress.
  factory ToolFailureGuard.from(ChatTurn turn, Iterable<ChatEvent> events) {
    final runtime =
        turn.providerStateJson?[SessionRuntimeMarkerService.runtimeContextKey];
    final saved = runtime is Map ? runtime[runtimeKey] : null;
    final savedCounts = saved is Map ? saved['failedRounds'] : null;
    final counts = <String, int>{
      if (savedCounts is Map)
        for (final entry in savedCounts.entries)
          if (entry.key is String && entry.value is int)
            entry.key as String: entry.value as int,
    };
    var refused = saved is Map && saved['refused'] == true;
    final failedInRound = <String, bool>{};

    void finishRound() {
      for (final entry in failedInRound.entries) {
        final count = counts[entry.key] ?? 0;
        if (count >= _failureLimit) continue;
        if (entry.value) {
          counts[entry.key] = count + 1;
        } else {
          counts.remove(entry.key);
        }
      }
      failedInRound.clear();
    }

    for (final event in events) {
      switch (event.eventType) {
        case ChatEventType.userMessage:
          if (event.userMessageKind == ChatEventUserMessageKind.followUp ||
              (event.payloadJson?['dispatchMode'] == 'steer' &&
                  event.userMessageKind !=
                      ChatEventUserMessageKind.systemReminder)) {
            counts.clear();
            failedInRound.clear();
            refused = false;
          }
        case ChatEventType.turnStatus:
          finishRound();
          if (event.content == skipReason) refused = true;
        case ChatEventType.toolResult || ChatEventType.toolError:
          final payload = event.payloadJson;
          if (payload == null || payload['toolName'] is! String) continue;
          final result = ToolResult.fromJson(payload);
          final name = result.toolName.trim();
          final action = result.externalActionOutcome;
          if (name.isEmpty ||
              result.isSkipped ||
              result.errorMessage == 'tool_cancelled' ||
              result.errorMessage == 'tool_blocked' ||
              action == ExternalActionOutcome.cancelled) {
            continue;
          }
          refused = false;
          final failed = event.eventType == ChatEventType.toolError ||
              result.status == ToolExecutionStatus.failure ||
              action == ExternalActionOutcome.failed;
          // Many calls may come from a single decision. A different tool's
          // success, or a sibling success in this batch, cannot mask failure.
          failedInRound[name] = failed || failedInRound[name] == true;
        default:
          break;
      }
    }
    finishRound();
    return ToolFailureGuard._(counts, refused);
  }

  /// Whether the current input has reached the failure limit for this tool.
  bool pauses(String name) =>
      (_failedRounds[name.trim()] ?? 0) >= _failureLimit;

  String _effectiveToolName(ModelToolCall call) {
    final direct = call.toolName.trim();
    if (direct == 'call_tool') {
      final target = call.arguments['name'];
      if (target is String && target.trim().isNotEmpty) {
        return target.trim();
      }
    }
    return direct;
  }

  bool _pausesCall(ModelToolCall call) {
    final direct = call.toolName.trim();
    if (pauses(direct)) return true;
    final effective = _effectiveToolName(call);
    return effective != direct && pauses(effective);
  }

  /// Only host-owned counts and the correction state cross compaction.
  Map<String, dynamic> toContinuation() => {
        if (_failedRounds.isNotEmpty) 'failedRounds': _failedRounds,
        if (_refused) 'refused': true,
      };

  /// Closes stale proposals without dispatching them. Give the model one
  /// correction if all its proposed work was paused, then surface the failure.
  ModelTurnDecision enforce(ModelTurnDecision decision) {
    if (!decision.toolCalls.any(_pausesCall)) {
      return decision;
    }
    final paused = decision.toolCalls
        .where(_pausesCall)
        .map((call) => pauses(call.toolName)
            ? call.toolName.trim()
            : _effectiveToolName(call));
    for (final name in paused.toSet()) {
      Logger.trace('ToolFailureGuard', 'tool.paused', data: {
        'toolName': name,
        'reason': skipReason,
      });
    }
    final skipped = [
      ...decision.skippedToolCalls,
      for (final call in decision.toolCalls)
        if (_pausesCall(call)) (call: call, reason: skipReason),
    ]..sort((a, b) => a.call.sequence.compareTo(b.call.sequence));
    final retained = decision.toolCalls
        .where((call) => !_pausesCall(call))
        .map(TurnDelivery.withoutDeliveryFlag)
        .toList();
    if (retained.isEmpty && _refused) {
      return decision.copyWith(
        toolCalls: const [],
        skippedToolCalls: skipped,
        diagnosticCode: terminalCode,
        assistantMessage: '所需工具连续失败，已停止重试。这次没有完成请求，你可以调整要求后再试。',
        isTerminal: true,
      );
    }
    return decision.copyWith(
      toolCalls: retained,
      skippedToolCalls: skipped,
      isTerminal: false,
    );
  }
}
