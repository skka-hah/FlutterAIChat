import 'dart:async';
import 'dart:collection';

import '../../services/tool_executor.dart';

/// Combines independent queries into one web_search tool result. The request
/// slots belong to one handler, never to another conversation or image search.
class WebSearchBatch {
  WebSearchBatch(this._search);

  /// Bound the submitted array before deduplication or provider fan-out.
  static const maxQueries = 4;
  final WebSearcher _search;

  // Simultaneous batch calls share one batch's worth of provider slots.
  // Single-query calls keep using the planner's normal parallel execution.
  int _available = maxQueries;
  final _waiting = Queue<Completer<void>>();

  Future<ToolResult> _request(String query, int maxResults) async {
    if (_available > 0) {
      _available--;
    } else {
      final slot = Completer<void>();
      _waiting.add(slot);
      await slot.future;
    }
    try {
      return await _search(
          query: query, maxResults: maxResults, includeImages: false);
    } catch (error) {
      // A throwing adapter must not discard successful sibling responses.
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        errorMessage:
            error is TimeoutException ? 'search_timeout' : 'search_failed',
      );
    } finally {
      if (_waiting.isEmpty) {
        _available++;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  /// [queries] are validated and unique. `queryOutcomes` preserves their
  /// order, status and pre-merge hit count or failure reason. Each retained
  /// source's `queryIndices` points to all its zero-based outcome positions.
  Future<ToolResult> run(List<String> queries,
      {required int maxResults}) async {
    final replies = await Future.wait(
      queries.map((query) => _request(query, maxResults)),
    );
    final outcomes = <Map<String, dynamic>>[];
    final rows = <List<Map<String, dynamic>>>[];
    final errors = <String>[];
    for (final (index, reply) in replies.indexed) {
      final hits = _hits(reply);
      if (hits == null) {
        final reason = reply.errorMessage ?? reply.data['reason'];
        errors.add(reply.status == ToolExecutionStatus.success
            ? 'invalid_response'
            : reason is String && reason.isNotEmpty
                ? reason
                : 'search_failed');
      }
      outcomes.add({
        'query': queries[index],
        if (reply.data['provider'] is String)
          'provider': reply.data['provider'],
        'status': hits == null ? 'failure' : 'success',
        if (hits == null) 'reason': errors.last else 'resultCount': hits.length,
      });
      rows.add(hits ?? const []);
    }

    final failed = errors.length == queries.length;
    final reason = failed
        ? (errors.toSet().length == 1 ? errors.first : 'search_failed')
        : null;
    return ToolResult(
      toolName: 'web_search',
      status:
          failed ? ToolExecutionStatus.failure : ToolExecutionStatus.success,
      summary: failed
          ? '联网搜索失败'
          : errors.isEmpty
              ? '已执行联网搜索'
              : '部分查询失败',
      errorMessage: reason,
      data: {
        'query': queries.join(' · '),
        'queryOutcomes': outcomes,
        if (failed) 'reason': reason else 'results': _merge(rows, maxResults),
      },
    );
  }

  // Null means the search supplied no valid response. An empty list is a
  // successful lookup with no hits. Neither can substitute for the other.
  List<Map<String, dynamic>>? _hits(ToolResult reply) {
    final raw = reply.data['results'];
    if (reply.status == ToolExecutionStatus.failure || raw is! List) {
      return null;
    }
    final hits = raw.whereType<Map<String, dynamic>>().where((hit) {
      final title = hit['title'];
      final url = hit['url'];
      return (url is String && url.trim().isNotEmpty) ||
          (title is String && title.trim().isNotEmpty);
    }).toList();
    return hits.isEmpty && raw.isNotEmpty ? null : hits;
  }

  // Take the first hit of each query before any second hit. Continue tracking
  // attribution for retained sources even when the list has reached its cap.
  List<Map<String, dynamic>> _merge(
    List<List<Map<String, dynamic>>> rows,
    int maxResults,
  ) {
    final merged = <Map<String, dynamic>>[];
    final owners = <String, List<int>>{};
    for (var rank = 0; rank < maxResults; rank++) {
      for (final (index, hits) in rows.indexed) {
        if (rank >= hits.length) continue;
        final hit = hits[rank];
        final rawUrl = hit['url'];
        final url = rawUrl is String ? rawUrl.trim() : '';
        final indices = owners[url];
        if (indices != null) {
          if (!indices.contains(index)) indices.add(index);
        } else if (merged.length < maxResults) {
          final matches = [index];
          if (url.isNotEmpty) owners[url] = matches;
          merged.add({...hit, 'queryIndices': matches});
        }
      }
    }
    return merged;
  }
}
