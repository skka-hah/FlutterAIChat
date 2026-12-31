import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../../models/chat_event.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_result.dart';
import '../../services/artifact/artifact_guideline_contract_builder.dart';
import '../../services/artifact/artifact_icon_data.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';

/// Optional local discovery on the two existing authoring guides. The catalog
/// is never part of a tool schema, a persisted result or the model context.
abstract final class ArtifactIconLookup {
  static const _limit = 16;
  static const _length = 48;
  static const _description =
      'Optional Lucide search: up to $_limit English names or short concepts.';

  /// The guide remains usable without a search or a separate tool call.
  static const schema = ToolArgumentSchema(properties: {
    'icon_queries': ToolArgumentProperty(
      type: 'array',
      description: _description,
      localizedDescription: LocalizedToolText(
        english: _description,
        chinese: '可选，按英文名称或简短英文关键词查找 Lucide 图标，最多 $_limit 项。',
      ),
      items: ToolArgumentProperty.string(
        description: '1–$_length characters',
        localizedDescription: LocalizedToolText(
          english: '1–$_length characters',
          chinese: '1–$_length 个字符',
        ),
      ),
    ),
  });

  /// Bound both the local search and the terms echoed into the transcript.
  static ToolArgumentResolution normalize(Map<String, dynamic> raw) {
    final queries = raw['icon_queries'];
    if (queries == null) return ToolArgumentResolution.valid(const {});
    if (queries is! List ||
        queries.length > _limit ||
        queries.any(
            (q) => q is! String || q.length > _length || q.trim().isEmpty)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_icon_queries',
        errorSummary: '图标查询需要简短的关键词列表',
        errorContextText:
            'Omit icon_queries or pass up to $_limit strings of 1–$_length characters.',
      );
    }
    final terms = queries
        .cast<String>()
        .map((q) => q.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' '))
        .toSet();
    return ToolArgumentResolution.valid({
      if (terms.isNotEmpty) 'icon_queries': terms.toList(),
    });
  }

  /// Return the current guide on first use and after theme or policy changes.
  /// Further searches in the same turn only need the new matches.
  static Map<String, dynamic> withMatches(
    ToolExecutionContext context,
    Map<String, dynamic> guide,
  ) {
    final queries = context.arguments['icon_queries'];
    if (queries is! List || queries.isEmpty) return guide;
    return {
      if (_hasCurrentGuide(context, guide))
        'usage': ArtifactGuidelineContractBuilder.authoringNote
      else
        ...guide,
      'icon_matches': {
        for (final q in queries.whereType<String>().take(_limit))
          if (q.length <= _length) q: _find(q),
      },
    };
  }

  static bool _hasCurrentGuide(
      ToolExecutionContext context, Map<String, dynamic> guide) {
    for (final event in context.currentTurnEvents.reversed) {
      if (event.eventType == ChatEventType.contextCompacted) break;
      final payload = event.payloadJson;
      if (event.eventType != ChatEventType.toolResult ||
          payload?['toolName'] != context.toolName ||
          payload?['status'] != ToolExecutionStatus.success.name) {
        continue;
      }
      final data = payload?['data'];
      if (data is! Map || !data.containsKey('rendering_rules')) continue;
      return guide.entries.every((entry) {
        final old = data[entry.key], value = entry.value;
        return old is List && value is List
            ? listEquals(old, value)
            : old == value;
      });
    }
    return false;
  }

  // Lazy, on-device index of the official tags and categories. SVG paths
  // are neither decoded nor scanned when looking up a name.
  static final _tags =
      (jsonDecode(lucideKeywords) as Map).cast<String, String>();
  static final _aliases =
      (jsonDecode(lucideAliases) as Map).cast<String, String>();
  static final _separator = RegExp('[^a-z0-9]+');
  static final _words = {
    for (final entry in _tags.entries)
      entry.key: entry.value.split(_separator).toSet(),
  };

  static List<String> _find(String query) {
    final terms = query
        .toLowerCase()
        .split(_separator)
        .where((s) => s.isNotEmpty)
        .toList();
    if (terms.isEmpty) return [];
    final key = terms.join('-');
    if (_tags.containsKey(key)) return [key];
    if (_aliases[key] case final name?) return [name];

    // Require all terms. Prefer a match in the name over a matching tag.
    final results = <({String name, int rank})>[];
    for (final entry in _words.entries) {
      final parts = entry.key.split('-');
      if (!terms.every((t) => parts.contains(t) || entry.value.contains(t))) {
        continue;
      }
      results.add((name: entry.key, rank: terms.where(parts.contains).length));
    }
    results.sort((a, b) {
      if (a.rank != b.rank) return b.rank.compareTo(a.rank);
      if (a.name.length != b.name.length) {
        return a.name.length.compareTo(b.name.length);
      }
      return a.name.compareTo(b.name);
    });
    return results.take(3).map((r) => r.name).toList();
  }
}
