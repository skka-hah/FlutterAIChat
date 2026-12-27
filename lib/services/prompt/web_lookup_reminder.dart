import '../../models/chat_event.dart';
import '../../models/tool/tool_result.dart';
import 'prompt_locale.dart';

/// Summarizes retrieval effort for the next decision only. No page text or
/// search terms become instructions, and the original results remain intact.
String? webLookupReminder(List<ChatEvent> events, PromptLocale locale) {
  final urls = <String>{};
  var searches = 0;
  var pages = 0;
  var failures = 0;
  var rounds = 0;

  for (final batch in _recentLookups(events)) {
    rounds++;
    for (final result in batch) {
      if (result.status == ToolExecutionStatus.failure) {
        failures++;
      } else if (result.toolName == 'fetch_webpage') {
        pages++;
      } else {
        searches++;
        final hits = result.data['results'];
        if (hits is! List) continue;
        for (final hit in hits.whereType<Map>()) {
          final url = hit['url'];
          if (url is String && url.trim().isNotEmpty) urls.add(url.trim());
        }
      }
    }
  }
  if (rounds == 0) return null;

  final text = locale == PromptLocale.chinese
      ? '''已连续联网查证 $rounds 轮。成功搜索 $searches 次，候选网址 ${urls.length} 个，成功读取网页 $pages 次，调用失败 $failures 次。网址数量不能证明有多少独立信源。
回到用户的核心问题。一般查询有依据时就简明作答，附上支持结论的链接，区分已核实的信息、报道和未知项。不要因没查到就断言不存在。仅为可能改变结论的关键缺口、必要核验或用户要求的深度继续查证。优先选择直接证据，遵守用户指定的范围、数量和交付要求。不要为额外背景或可选图解扩大检索。'''
      : '''Consecutive web lookup rounds: $rounds. Successful searches: $searches. Distinct candidate URLs: ${urls.length}. Successful page reads: $pages. Failed calls: $failures. URL counts do not establish independent corroboration.
Return to the user's core question. For ordinary inquiries, answer concisely as soon as supported, linking evidence and distinguishing verified facts, reports and unknowns. Finding no evidence does not prove absence. Continue targeted checks only for gaps that could change the conclusion, required verification or the depth the user requested. Prefer direct evidence and honor the user's limits on scope, quantities and deliverables. Avoid expanding the search for extra background or optional graphics.''';
  return '<system-reminder>\n$text\n</system-reminder>';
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
