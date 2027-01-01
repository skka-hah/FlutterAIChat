import 'dart:convert';

import '../models/tool/tool_result.dart';

/// Formats `tool_search` results into bounded, planner-ready context text.
///
/// Used both by `ToolSearchToolHandler` (for `data['content']`) and as the
/// projection hook for `ToolResultContextProjector`.
class ToolSearchResultFormatter {
  static const int _maxDescriptionRunes = 320;
  static const int _maxSchemaRunes = 900;
  static const int _maxTotalRunes = 6000;

  const ToolSearchResultFormatter._();

  /// Formats normalized tool entries returned by `tool_search`.
  static String formatEntries({
    required String query,
    required int totalMatched,
    required List<Map<String, dynamic>> tools,
  }) {
    final normalizedQuery = query.trim();
    if (tools.isEmpty || totalMatched <= 0) {
      return normalizedQuery.isEmpty
          ? 'tool_search found no available deferred tools for this session.'
          : 'tool_search found no matching deferred tools for query '
              '"$normalizedQuery".';
    }

    final header = normalizedQuery.isEmpty
        ? 'tool_search found $totalMatched available deferred '
            '${totalMatched == 1 ? 'tool' : 'tools'} '
            '(showing ${tools.length}):'
        : 'tool_search matched $totalMatched deferred '
            '${totalMatched == 1 ? 'tool' : 'tools'} for "$normalizedQuery" '
            '(showing ${tools.length}):';

    final lines = <String>[
      header,
      'Invoke any tool below with call_tool(name: "<exact name>", arguments: {...}).',
    ];

    for (var i = 0; i < tools.length; i++) {
      final entry = tools[i];
      final name = _cleanText(entry['name'], 120);
      if (name == null) continue;
      final title = _cleanText(entry['title'], 120);
      final category = _cleanText(entry['category'], 48) ?? 'general';
      final description = _cleanText(entry['description'], _maxDescriptionRunes);
      final requiresExplicit = entry['requiresExplicitApproval'] == true;
      final requiresConfirmation =
          requiresExplicit || entry['requiresConfirmation'] == true;

      final flags = <String>[
        'category: $category',
        if (requiresExplicit)
          'explicit_approval_required'
        else if (requiresConfirmation)
          'confirmation_required'
        else
          'auto_run',
      ];
      final titleSuffix =
          title != null && title != name ? ' ($title)' : '';
      lines.add('${i + 1}. $name$titleSuffix [${flags.join(', ')}]');
      if (description != null) {
        lines.add('   description: $description');
      }
      final schema = entry['inputSchema'];
      if (schema is Map) {
        final encoded = _boundedRunes(jsonEncode(schema), _maxSchemaRunes);
        lines.add('   inputSchema: $encoded');
      }
    }

    if (totalMatched > tools.length) {
      lines.add(
        '[Showing ${tools.length} of $totalMatched matches. '
        'Refine query or raise limit to view more.]',
      );
    }

    return _boundedRunes(lines.join('\n'), _maxTotalRunes);
  }

  /// Projects a persisted `tool_search` [ToolResult] for planner replay.
  static String? projectResult(ToolResult result) {
    final rawTools = result.data['tools'];
    if (rawTools is! List) {
      final content = _cleanText(result.data['content'], _maxTotalRunes);
      return content;
    }
    final tools = rawTools
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    final query = result.data['query'] is String
        ? (result.data['query'] as String)
        : '';
    final totalMatched = result.data['totalMatched'] is int
        ? result.data['totalMatched'] as int
        : tools.length;
    return formatEntries(
      query: query,
      totalMatched: totalMatched,
      tools: tools,
    );
  }

  static String? _cleanText(Object? value, int runeLimit) {
    if (value is! String) return null;
    final stripped = value
        .replaceAll(
          RegExp(r'[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (stripped.isEmpty) return null;
    return _boundedRunes(stripped, runeLimit);
  }

  static String _boundedRunes(String text, int runeLimit) {
    final excerpt = String.fromCharCodes(text.runes.take(runeLimit));
    return excerpt.length == text.length ? text : '$excerpt… [truncated]';
  }
}
