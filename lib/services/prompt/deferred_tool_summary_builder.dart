import '../../models/chat_event.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_policy.dart';
import '../../tools/handlers/call_tool_handler.dart';
import '../../tools/handlers/tool_search_tool_handler.dart';
import '../tool_policy_service.dart';

/// Builds a compact, schema-free, secret-free summary of currently authorized
/// deferred tools for injection into ephemeral runtime user context.
class DeferredToolSummaryBuilder {
  static const int _maxCategoryLines = 6;
  static const int _maxExampleTitlesPerCategory = 3;
  static const int _maxTotalChars = 480;

  const DeferredToolSummaryBuilder();

  /// Returns a `# deferredTools` section when `tool_search` is active and at
  /// least one deferred tool is currently authorized, or `null` otherwise.
  Future<String?> buildSummary({
    required List<ToolDefinition> definitions,
    required ToolPolicyService toolPolicyService,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
  }) async {
    if (definitions.isEmpty) {
      return null;
    }
    final hasToolSearch = definitions.any(
      (def) => def.name == ToolSearchToolHandler.toolName,
    );
    if (!hasToolSearch) {
      return null;
    }

    final authorized = <ToolDefinition>[];
    for (final def in definitions) {
      if (def.name == ToolSearchToolHandler.toolName ||
          def.name == CallToolHandler.toolName ||
          def.resolvedRuntimeKind == ToolRuntimeKind.userInteraction ||
          !def.isDeferredTool) {
        continue;
      }
      final access = await toolPolicyService.resolveToolAccess(
        def,
        currentTurnEvents: currentTurnEvents,
      );
      if (!access.isVisibleToPlanner ||
          access.executionDecision == ToolPolicyDecision.blocked) {
        continue;
      }
      authorized.add(def);
    }

    if (authorized.isEmpty) {
      return null;
    }

    final categoryBuckets = <String, List<String>>{};
    final mcpServerCounts = <String, int>{};

    for (final def in authorized) {
      if (def.name.startsWith('mcp__')) {
        final serverLabel = _extractMcpServerLabel(def);
        final key = serverLabel == null ? 'mcp' : 'mcp ($serverLabel)';
        mcpServerCounts.update(key, (count) => count + 1, ifAbsent: () => 1);
      } else {
        final category = def.effectiveDeferredCategory ?? 'general';
        final list = categoryBuckets.putIfAbsent(category, () => <String>[]);
        list.add(_compactLabel(def.title, 28));
      }
    }

    final entries = <({String sortKey, String line, int count})>[];
    final sortedCategories = categoryBuckets.keys.toList()..sort();
    for (final category in sortedCategories) {
      final titles = categoryBuckets[category]!;
      final preview = titles.take(_maxExampleTitlesPerCategory).join(', ');
      final countLabel = titles.length == 1 ? '1 tool' : '${titles.length} tools';
      entries.add((
        sortKey: '0_$category',
        line: '- $category: $countLabel ($preview)',
        count: titles.length,
      ));
    }

    final sortedMcp = mcpServerCounts.keys.toList()..sort();
    for (final label in sortedMcp) {
      final count = mcpServerCounts[label]!;
      final countLabel = count == 1 ? '1 tool' : '$count tools';
      entries.add((
        sortKey: '1_$label',
        line: '- $label: $countLabel',
        count: count,
      ));
    }

    final lines = <String>[
      '# deferredTools',
      'Additional tools are available on demand via tool_search and call_tool:',
    ];
    var totalChars = lines.join('\n').length;
    var omittedTools = 0;

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (i >= _maxCategoryLines ||
          totalChars + entry.line.length + 1 > _maxTotalChars - 40) {
        omittedTools += entry.count;
        continue;
      }
      lines.add(entry.line);
      totalChars += entry.line.length + 1;
    }

    if (omittedTools > 0) {
      final suffix =
          omittedTools == 1 ? '1 more tool' : '$omittedTools more tools';
      lines.add('- ...and $suffix (discoverable via tool_search)');
    }

    return lines.join('\n');
  }

  static String? _extractMcpServerLabel(ToolDefinition def) {
    final title = def.title.trim();
    final separator = title.indexOf(' · ');
    if (separator > 0) {
      final serverName = _compactLabel(title.substring(0, separator), 32);
      if (serverName.isNotEmpty) {
        return serverName;
      }
    }
    return null;
  }

  static String _compactLabel(String raw, int maxChars) {
    final cleaned = raw
        .replaceAll(
          RegExp(r'[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.length <= maxChars) return cleaned;
    return '${cleaned.substring(0, maxChars - 1)}…';
  }
}
