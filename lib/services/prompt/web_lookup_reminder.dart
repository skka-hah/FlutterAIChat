import '../../models/chat_event.dart';
import '../../models/tool/tool_result.dart';
import '../web_lookup_budget.dart';
import 'prompt_locale.dart';

/// Summarizes retrieval effort for the next decision only. No page text or
/// search terms become instructions, and the original results remain intact.
String? webLookupReminder(List<ChatEvent> events, PromptLocale locale,
    {WebLookupBudget? budget}) {
  if (budget != null && budget.used > 0 && budget.remaining == 0) {
    final text = locale == PromptLocale.chinese
        ? '本次网页查证已结束。依据已有资料回答并引用支持结论的来源。明确说明哪些事实尚未核实，未找到证据不能据此断言不存在。仅继续用户要求的其他必要工作。'
        : 'Web retrieval for this request is complete. Answer using available evidence and cite supporting sources. State what could not be verified. Lack of evidence does not establish absence. Continue only other necessary work the user requested.';
    return '<system-reminder>\n$text\n</system-reminder>';
  }
  final urls = <String>{};
  var searches = 0;
  var pages = 0;
  var failures = 0;
  var rounds = 0;

  for (final batch in _recentLookups(events)) {
    rounds++;
    for (final result in batch) {
      final outcomes = result.data['queryOutcomes'];
      if (result.toolName == 'web_search' &&
          outcomes is List &&
          outcomes.isNotEmpty) {
        for (final outcome in outcomes.whereType<Map>()) {
          if (outcome['status'] == 'success') {
            searches++;
          } else {
            failures++;
          }
        }
      } else if (result.status == ToolExecutionStatus.failure) {
        failures++;
      } else if (result.toolName == 'fetch_webpage') {
        pages++;
      } else {
        searches++;
      }
      if (result.toolName == 'web_search' &&
          result.status == ToolExecutionStatus.success) {
        final hits = result.data['results'];
        if (hits is! List) continue;
        for (final hit in hits.whereType<Map>()) {
          final url = hit['url'];
          if (url is String && url.trim().isNotEmpty) urls.add(url.trim());
        }
      }
    }
  }
  // A remaining allowance is a ceiling, never a quota. Keep the reminder
  // local to active lookups and do not urge more research after other work.
  if (rounds == 0) return null;
  final allowance = budget == null || budget.used == 0
      ? ''
      : locale == PromptLocale.chinese
          ? '必要时最多还可联网查证 ${budget.remaining} 轮，无需用完。\n'
          : 'At most ${budget.remaining} further web rounds if needed. Stop earlier when possible.\n';

  final text = locale == PromptLocale.chinese
      ? '''已连续联网查证 $rounds 轮。成功搜索 $searches 次，候选网址 ${urls.length} 个，成功读取网页 $pages 次，调用失败 $failures 次。不同网址可能转载同一来源。
优先回答用户的核心问题，已有依据时简明作答。引用返回的原始链接，区分已核实的事实、报道和未知项。证据不足就说明局限，避免推测来由或断言不存在。只有关键缺口可能改变结论、确需核验或用户要求时才补查。遵守用户指定的范围、数量和交付形式。'''
      : '''Consecutive web rounds: $rounds. Successful queries: $searches. Distinct candidate URLs: ${urls.length}. Successful reads: $pages. Failures: $failures. Different URLs may repeat the same source.
Answer the core question concisely as soon as supported. Cite exact returned URLs. Distinguish verified facts, reports and unknowns. When evidence is missing, state the limits without guessing origins or claiming absence. Check further only for gaps that could change the answer, required verification or requested depth. Honor the user's scope, quantities and deliverables.''';
  return '<system-reminder>\n$allowance$text\n</system-reminder>';
}

// Count whole decisions, independent of the completion order of parallel calls.
// A follow-up, an interaction or a mixed batch ends this window.
Iterable<List<ToolResult>> _recentLookups(List<ChatEvent> events) sync* {
  var batch = <ToolResult>[];
  for (final event in events.reversed) {
    switch (event.eventType) {
      case ChatEventType.userMessage:
        if (event.userMessageKind != ChatEventUserMessageKind.systemReminder) {
          return;
        }
      case ChatEventType.userInteractionResult:
      case ChatEventType.finalAnswer:
        return;
      case ChatEventType.assistantTurnSnapshot:
        if (batch.isEmpty) return;
        yield batch;
        batch = [];
      case ChatEventType.toolResult:
      case ChatEventType.toolError:
        final payload = event.payloadJson;
        if (payload == null) return;
        final result = ToolResult.fromJson(payload);
        if (result.isSkipped || (result.providerCallId ?? '').isEmpty) continue;
        if (result.toolName != 'web_search' &&
            result.toolName != 'fetch_webpage') {
          return;
        }
        if (event.eventType == ChatEventType.toolError &&
            result.status == ToolExecutionStatus.success) {
          return;
        }
        batch.add(result);
      default:
        break;
    }
  }
}
