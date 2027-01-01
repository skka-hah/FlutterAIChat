import '../../models/chat_event.dart';
import '../../models/tool/tool_result.dart';
import 'prompt_locale.dart';

/// Advisory only. Never copy untrusted tool names, arguments or results into
/// instructions. A matching request can still be a legitimate retry or poll.
String? repeatToolReminder(List<ChatEvent> events, PromptLocale locale) {
  final count = _consecutiveAttempts(events);
  if (count < 3) return null;
  final chinese = locale == PromptLocale.chinese;
  final summary = chinese
      ? '已连续 $count 次用相同参数调用同一工具。'
      : 'The last $count calls used the same tool and arguments.';
  final advice = switch (count) {
    >= 8 => chinese
        ? '检查是否陷入循环。若没有具体理由期待新结果，请用现有证据作答并说明未解决之处，或改用能推进任务的办法。'
        : 'Check for a loop. Unless you have a specific reason to expect a new result, answer from the available evidence and state any gaps, or take a different approach that advances the task.',
    >= 5 => chinese
        ? '比较已有结果。若没有进展，优先换一种方式处理剩余问题，或说明当前限制。'
        : 'Compare the results so far. If progress has stalled, try a different approach to the outstanding issue or explain the limitation.',
    _ => chinese
        ? '再次调用前，检查能否直接使用已有结果。'
        : 'Before repeating the call, check whether an existing result is sufficient.',
  };
  final retry = chinese
      ? '必要的重试或轮询仍可继续。重复有副作用的操作前，先核实上次结果和授权。'
      : 'Retry or poll when needed. Before repeating a side effect, verify the previous outcome and authorization.';
  return '<system-reminder>\n$summary $advice $retry\n</system-reminder>';
}

// Walk proposals in reverse order, consuming each corresponding receipt once.
// Concurrent results can arrive in any order. IDs belong to one decision.
int _consecutiveAttempts(List<ChatEvent> events) {
  final receipts = <String, Map<String, dynamic>>{};
  String? tool;
  Map<String, dynamic>? arguments;
  var count = 0;
  for (final event in events.reversed) {
    if (event.turnId != events.last.turnId ||
        event.groupId != events.last.groupId) {
      break;
    }
    final data = event.payloadJson;
    switch (event.eventType) {
      case ChatEventType.userMessage:
        if (event.userMessageKind != ChatEventUserMessageKind.systemReminder) {
          return count;
        }
      case ChatEventType.userInteractionResult:
      case ChatEventType.assistantToolConfirmation:
      case ChatEventType.finalAnswer:
        return count;
      case ChatEventType.assistantTurnSnapshot:
        // Filtered calls have a skipped receipt and no execution proposal.
        if (receipts.values
            .any((r) => r['errorMessage'] != 'tool_not_executed')) {
          return count;
        }
        receipts.clear();
      case ChatEventType.toolResult:
      case ChatEventType.toolError:
        final id = data?['providerCallId'];
        if (data == null || id is! String || id.trim().isEmpty) return count;
        if (receipts.containsKey(id)) return count;
        receipts[id] = data;
      case ChatEventType.assistantToolCall:
        final id = data?['providerCallId'];
        final receipt = receipts.remove(id);
        final name = data?['toolName'];
        final args = data?['arguments'];
        final unwrappedMatchesReceipt = name == 'call_tool' &&
            args is Map &&
            args['name'] is String &&
            (args['name'] as String).trim() == receipt?['toolName'];
        if (receipt == null ||
            name is! String ||
            name.trim().isEmpty ||
            (name != receipt['toolName'] && !unwrappedMatchesReceipt) ||
            args is! Map<String, dynamic> ||
            data?['stepId'] != receipt['stepId']) {
          return count;
        }
        final error = receipt['errorMessage'];
        if (error == 'tool_not_executed' || error == 'tool_blocked') continue;
        if (error == 'tool_cancelled') return count;
        if (receipt['status'] != ToolExecutionStatus.success.name &&
            receipt['status'] != ToolExecutionStatus.failure.name) {
          return count;
        }
        tool ??= name;
        arguments ??= args;
        if (tool != name || !_sameArgument(arguments, args)) return count;
        count++;
      default:
        break;
    }
  }
  return count;
}

// JSON object member order is irrelevant. Array position, nulls and the
// contents of strings (including whitespace in source text) are significant.
bool _sameArgument(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every(
            (key) => b.containsKey(key) && _sameArgument(a[key], b[key]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameArgument(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
