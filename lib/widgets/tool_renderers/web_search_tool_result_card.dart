import 'package:flutter/material.dart';

import '../../models/tool/tool_result.dart';
import '../../services/webpage_text.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/core/tool_display_names.dart';
import '../shared/app_bottom_sheet.dart';
import '../chat_blocks/web_source_tile.dart';
import '../markdown/reader_link.dart';
import 'research_tool_card_shell.dart';

/// Count only the returned candidates, without requesting their thumbnails.
String imageSearchResultLabel(Object? images) {
  final count = images is List ? images.whereType<Map>().length : 0;
  return count == 0 ? '无可用图片' : '$count 张';
}

class WebSearchToolResultCard extends StatelessWidget {
  const WebSearchToolResultCard({
    super.key,
    required this.result,
  });

  final ToolResult result;

  @override
  Widget build(BuildContext context) {
    final data = result.data;
    final query = (data['query'] ?? '').toString();
    if (result.toolName.trim() == 'image_search') {
      return ResearchToolCardShell(
        toolName: result.toolName,
        actionLabel: resolveToolDisplayName(result.toolName),
        primaryText: query.trim(),
        statusLabel: result.status == ToolExecutionStatus.success
            ? imageSearchResultLabel(data['images'])
            : result.statusLabel,
        statusColor: resultStatusColor(context, result),
      );
    }
    final results = _normalizeResults(data['results']);
    final outcomes = data['queryOutcomes'];
    final partial = result.status == ToolExecutionStatus.success &&
        outcomes is List &&
        outcomes.whereType<Map>().any((item) => item['status'] == 'failure');

    return ResearchToolCardShell(
      toolName: result.toolName,
      actionLabel: '联网搜索',
      primaryText: _buildPrimaryText(
        query: query,
        resultsCount: results.length,
      ),
      statusLabel: partial ? '部分失败' : result.statusLabel,
      statusColor: partial
          ? context.appThemeSpec.workflowWarning
          : resultStatusColor(context, result),
      compactSuccess: !partial && result.status == ToolExecutionStatus.success,
      detailHint: results.isEmpty ? null : '查看搜索结果',
      onTap: results.isEmpty
          ? null
          : () => showResearchSources(context, query, results),
    );
  }

  String _buildPrimaryText({
    required String query,
    required int resultsCount,
  }) {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      return resultsCount <= 0 ? '搜索结果' : '$resultsCount 条结果';
    }
    if (resultsCount <= 0) {
      return trimmedQuery;
    }
    return '$trimmedQuery · $resultsCount 条结果';
  }

  List<Map<String, dynamic>> _normalizeResults(Object? value) {
    if (value is! List) {
      return const [];
    }
    return value.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }
}

/// Search candidates remain available even if the answer cited none of them.
Future<void> showResearchSources(
  BuildContext context,
  String query,
  List<Map<String, dynamic>> results,
) async {
  final spacing = Theme.of(context).extension<AppSpacing>()!;

  final selected = await showAppBottomSheet<Uri>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: query.trim().isEmpty ? '联网搜索结果' : query.trim(),
    subtitle: '${results.length} 条结果',
    bodyPadding: EdgeInsets.fromLTRB(
      spacing.lg,
      spacing.xxs,
      spacing.lg,
      spacing.lg,
    ),
    body: ListView.separated(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: results.length,
      separatorBuilder: (_, __) => SizedBox(height: spacing.xs),
      itemBuilder: (context, index) {
        final item = results[index];
        final uri = readerWebDestination(item['url']);
        return WebSourceTile(
          destination: uri,
          iconUri:
              uri == null ? null : sameOriginWebpageIcon(uri, item['iconUrl']),
          title: readableWebpageTitle(item['title']) ??
              (uri != null ? '' : readableWebpageTitle(item['source']) ?? ''),
          snippet:
              readableWebpagePreview((item['snippet'] ?? '').toString().trim()),
          onOpen: (uri) => Navigator.pop(context, uri),
        );
      },
    ),
  );
  if (context.mounted && selected != null) {
    await openReaderLink(context, selected);
  }
}
