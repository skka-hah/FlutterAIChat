import 'package:flutter/foundation.dart';

import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_policy.dart';
import '../../models/tool/tool_result.dart';
import '../../services/prompt/prompt_locale.dart';
import '../../services/tool_policy_service.dart';
import '../../services/tool_search_result_formatter.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import '../core/tool_runtime_registry.dart';
import 'call_tool_handler.dart';

/// Discovers authorized deferred tools on demand without inflating the eager
/// wire `tools[]` schema list sent on every planner iteration.
class ToolSearchToolHandler extends ToolHandler {
  static const String toolName = 'tool_search';
  static const int defaultLimit = 8;
  static const int maxLimit = 20;
  static const int _maxQueryLength = 200;

  ToolSearchToolHandler({
    required ToolRuntimeRegistry Function() registryProvider,
    required ToolPolicyService? Function() toolPolicyServiceProvider,
    String Function()? platformProvider,
  })  : _registryProvider = registryProvider,
        _toolPolicyServiceProvider = toolPolicyServiceProvider,
        _platformProvider = platformProvider ?? resolveCurrentRuntimePlatform;

  final ToolRuntimeRegistry Function() _registryProvider;
  final ToolPolicyService? Function() _toolPolicyServiceProvider;
  final String Function() _platformProvider;

  static const String _englishDescription =
      'Search available deferred tools (such as calendar, reminders, system '
      'sharing, repository docs, and connected remote MCP tools) to inspect '
      'their exact names, descriptions, confirmation requirements, and JSON '
      'input schemas. Pass space-separated keywords in query, or omit/pass an '
      'empty query to browse all available deferred tools. After finding a '
      'tool, invoke it with call_tool.';

  static const String _chineseDescription =
      '搜索当前可用的扩展/延迟加载工具（如日历、提醒、系统分享、仓库文档目录以及已连接的远程 MCP 工具），'
      '获取其精确工具名、说明、确认策略和 JSON 参数结构。可传入空格分隔的关键词，或省略/传空字符串浏览全部可用扩展工具；'
      '查到后使用 call_tool 调用。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Search Tools',
        localizedTitle: LocalizedToolText(
          english: 'Search Tools',
          chinese: '搜索扩展工具',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        parameters: {
          'query': 'string?',
          'limit': 'int?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description:
                  'Optional search keywords (case-insensitive). Omit or pass an empty string to browse all available deferred tools.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional search keywords (case-insensitive). Omit or pass an empty string to browse all available deferred tools.',
                chinese: '可选搜索关键词（不区分大小写）。省略或传空字符串时浏览全部可用扩展工具。',
              ),
            ),
            'limit': ToolArgumentProperty.integer(
              description:
                  'Optional maximum number of matching tools to return (1 to 20, default 8).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional maximum number of matching tools to return (1 to 20, default 8).',
                chinese: '可选最大返回工具数（1 到 20，默认 8）。',
              ),
            ),
          },
          required: [],
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        requiresConfirmation: false,
        supportedPlatforms: [
          'android',
          'ios',
          'macos',
          'windows',
          'linux',
          'web',
        ],
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawQuery = rawArguments['query'];
    var normalizedQuery = '';
    if (rawQuery != null) {
      if (rawQuery is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_query',
          errorSummary: '搜索扩展工具失败：query 必须是字符串',
        );
      }
      final trimmed = rawQuery.trim();
      normalizedQuery = trimmed.length > _maxQueryLength
          ? trimmed.substring(0, _maxQueryLength)
          : trimmed;
    }

    final rawLimit = rawArguments['limit'];
    var normalizedLimit = defaultLimit;
    if (rawLimit != null) {
      if (rawLimit is! num ||
          !rawLimit.isFinite ||
          rawLimit != rawLimit.truncate()) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_limit',
          errorSummary: '搜索扩展工具失败：limit 必须是整数',
        );
      }
      normalizedLimit = rawLimit.toInt().clamp(1, maxLimit);
    }

    return ToolArgumentResolution.valid({
      'query': normalizedQuery,
      'limit': normalizedLimit,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final policyService = _toolPolicyServiceProvider();
    if (policyService == null) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '搜索扩展工具失败：工具策略服务不可用',
        errorMessage: 'tool_policy_unavailable',
        data: {'reason': 'tool_policy_unavailable'},
      );
    }

    final query = (context.arguments['query'] as String? ?? '').trim();
    final limit =
        (context.arguments['limit'] as int? ?? defaultLimit).clamp(1, maxLimit);
    final locale =
        context.localAgentExecution?.locale ?? PromptLocale.english;
    final platform = _platformProvider();
    final registry = _registryProvider();
    final platformDefinitions = registry.getDefinitionsForPlatform(platform);

    final authorizedCandidates = <_AuthorizedDeferredTool>[];
    for (final def in platformDefinitions) {
      if (def.name == toolName || def.name == CallToolHandler.toolName) {
        continue;
      }
      if (def.resolvedRuntimeKind == ToolRuntimeKind.userInteraction) {
        continue;
      }
      if (!def.isDeferredTool) {
        continue;
      }
      final access = await policyService.resolveToolAccess(
        def,
        currentTurnEvents: context.currentTurnEvents,
      );
      if (!access.isVisibleToPlanner ||
          access.executionDecision == ToolPolicyDecision.blocked) {
        continue;
      }
      authorizedCandidates.add(
        _AuthorizedDeferredTool(
          definition: def,
          requiresConfirmation:
              access.executionDecision == ToolPolicyDecision.requireConfirmation,
        ),
      );
    }

    final matched = _matchAndRank(
      candidates: authorizedCandidates,
      query: query,
    );
    final limited = matched.take(limit).toList(growable: false);
    final entries = <Map<String, dynamic>>[
      for (final item in limited)
        {
          'name': item.definition.name,
          'title': item.definition.resolveTitle(locale),
          'description': item.definition.resolveDescriptionForModel(locale),
          'category': item.definition.effectiveDeferredCategory ?? 'general',
          'requiresConfirmation': item.requiresConfirmation,
          'requiresExplicitApproval': item.definition.requiresExplicitApproval,
          'inputSchema': item.definition.toPlannerJsonSchema(locale: locale),
        },
    ];
    final formattedContent = ToolSearchResultFormatter.formatEntries(
      query: query,
      totalMatched: matched.length,
      tools: entries,
    );
    final summary = matched.isEmpty
        ? '未找到匹配的扩展工具'
        : '找到 ${matched.length} 个扩展工具';

    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: summary,
      data: {
        'query': query,
        'limit': limit,
        'totalMatched': matched.length,
        'tools': entries,
        'content': formattedContent,
      },
    );
  }

  List<_AuthorizedDeferredTool> _matchAndRank({
    required List<_AuthorizedDeferredTool> candidates,
    required String query,
  }) {
    if (query.isEmpty) {
      final sorted = List<_AuthorizedDeferredTool>.from(candidates)
        ..sort((a, b) {
          final catA = a.definition.effectiveDeferredCategory ?? 'general';
          final catB = b.definition.effectiveDeferredCategory ?? 'general';
          final byCat = catA.compareTo(catB);
          return byCat != 0
              ? byCat
              : a.definition.name.compareTo(b.definition.name);
        });
      return sorted;
    }

    final normalizedQuery = query.toLowerCase();
    final tokens = normalizedQuery
        .split(RegExp(r'[\s,;/]+'))
        .where((token) => token.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (tokens.isEmpty) {
      return candidates;
    }

    final allTokenMatches = <_ScoredTool>[];
    final anyTokenMatches = <_ScoredTool>[];
    for (final candidate in candidates) {
      final scored = _scoreCandidate(
        candidate: candidate,
        normalizedQuery: normalizedQuery,
        tokens: tokens,
      );
      if (scored == null) continue;
      if (scored.matchedTokens == tokens.length) {
        allTokenMatches.add(scored);
      } else {
        anyTokenMatches.add(scored);
      }
    }

    final selected =
        allTokenMatches.isNotEmpty ? allTokenMatches : anyTokenMatches;
    selected.sort((a, b) {
      final byTokens = b.matchedTokens.compareTo(a.matchedTokens);
      if (byTokens != 0) return byTokens;
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.candidate.definition.name
          .compareTo(b.candidate.definition.name);
    });
    return selected.map((item) => item.candidate).toList(growable: false);
  }

  _ScoredTool? _scoreCandidate({
    required _AuthorizedDeferredTool candidate,
    required String normalizedQuery,
    required List<String> tokens,
  }) {
    final def = candidate.definition;
    final nameLower = def.name.toLowerCase();
    final nameSpaced = nameLower.replaceAll(RegExp(r'[_\-]+'), ' ');
    final categoryLower = (def.effectiveDeferredCategory ?? '').toLowerCase();
    final keywordLowers = [
      for (final kw in def.searchKeywords) kw.toLowerCase(),
    ];
    final titles = [
      def.title.toLowerCase(),
      if (def.localizedTitle?.english case final String en) en.toLowerCase(),
      if (def.localizedTitle?.chinese case final String zh) zh.toLowerCase(),
    ];
    final descriptions = [
      def.descriptionForModel.toLowerCase(),
      if (def.localizedDescriptionForModel?.english case final String en)
        en.toLowerCase(),
      if (def.localizedDescriptionForModel?.chinese case final String zh)
        zh.toLowerCase(),
    ];

    var score = 0;
    var matchedTokens = 0;
    if (nameLower == normalizedQuery) {
      score += 100;
    } else if (nameLower.contains(normalizedQuery) ||
        nameSpaced.contains(normalizedQuery)) {
      score += 40;
    }

    for (final token in tokens) {
      var tokenMatched = false;
      if (nameLower.contains(token) || nameSpaced.contains(token)) {
        score += 30;
        tokenMatched = true;
      }
      if (categoryLower.isNotEmpty && categoryLower.contains(token)) {
        score += 25;
        tokenMatched = true;
      }
      if (keywordLowers.any((kw) => kw.contains(token))) {
        score += 20;
        tokenMatched = true;
      }
      if (titles.any((title) => title.contains(token))) {
        score += 15;
        tokenMatched = true;
      }
      if (descriptions.any((desc) => desc.contains(token))) {
        score += 5;
        tokenMatched = true;
      }
      if (tokenMatched) {
        matchedTokens += 1;
      }
    }

    if (matchedTokens == 0) return null;
    return _ScoredTool(
      candidate: candidate,
      matchedTokens: matchedTokens,
      score: score,
    );
  }
}

class _AuthorizedDeferredTool {
  final ToolDefinition definition;
  final bool requiresConfirmation;

  const _AuthorizedDeferredTool({
    required this.definition,
    required this.requiresConfirmation,
  });
}

class _ScoredTool {
  final _AuthorizedDeferredTool candidate;
  final int matchedTokens;
  final int score;

  const _ScoredTool({
    required this.candidate,
    required this.matchedTokens,
    required this.score,
  });
}

/// Resolves the canonical platform string matching `ToolDefinition.supportedPlatforms`.
String resolveCurrentRuntimePlatform() {
  if (kIsWeb) {
    return 'web';
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.linux:
      return 'linux';
    case TargetPlatform.fuchsia:
      return 'android';
  }
}
