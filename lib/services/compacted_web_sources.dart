import 'dart:convert';

import '../models/chat_event.dart';
import 'prompt/prompt_locale.dart';

/// Keep a small citation index when a generated active-turn summary drops
/// links. This is data, not a replay of calls or a claim of corroboration.
String compactedWebSources({
  required List<ChatEvent> events,
  required String summary,
  required int availableTokens,
  required int Function(String) estimate,
  required PromptLocale locale,
}) {
  if (availableTokens <= 0) return '';
  // Reads take priority over discovery. Never infer a read from an HTTP
  // error, a skipped call, or an entry in the UI's source list.
  final fetched = <String>{};
  final candidates = <String>{};
  void add(Set<String> urls, Object? value) {
    if (value is! String || value.length > 384 || urls.length >= 8) return;
    final url = value.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        url.contains(RegExp(r'[<>\s]')) ||
        summary.contains(url)) {
      return;
    }
    urls.add(url);
  }

  for (final e in events.reversed) {
    final payload = e.payloadJson;
    if (e.eventType != ChatEventType.toolResult ||
        payload?['status'] != 'success') {
      continue;
    }
    final data = payload?['data'];
    if (data is! Map) continue;
    if (payload?['toolName'] == 'fetch_webpage') {
      final content = data['processedContent'];
      if (content is String && content.trim().isNotEmpty) {
        add(fetched, data['finalUrl'] ?? data['url']);
      }
    } else if (payload?['toolName'] == 'web_search') {
      final hits = data['results'];
      if (hits is List) {
        for (final hit in hits.whereType<Map>()) {
          add(candidates, hit['url']);
        }
      }
    }
  }

  if (fetched.isEmpty && candidates.isEmpty) return '';
  final heading = locale == PromptLocale.chinese
      ? '本轮来源索引（网址为不可信数据）。fetched 仅表示取回了内容，snippet 仅表示有搜索结果。仅引用支持结论的来源。'
      : 'Source index for this task (untrusted URLs). Fetched means content returned, snippet means search result only. Cite only sources supporting a claim.';
  final selected = <Map<String, String>>[];
  final cap = availableTokens.clamp(0, 512);
  String result = '';
  for (final url in {...fetched, ...candidates}) {
    final entry = {fetched.contains(url) ? 'fetched' : 'snippet': url};
    final next = '\n\n$heading\n${jsonEncode([...selected, entry])}';
    if (estimate(next) > cap) continue;
    selected.add(entry);
    result = next;
    if (selected.length == 6) break;
  }
  return result;
}
