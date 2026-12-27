import 'package:flutter/material.dart';

import '../../models/tool/tool_result.dart';
import '../../services/webpage_text.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../chat_blocks/web_source_tile.dart';
import '../markdown/reader_link.dart';
import '../markdown/flutter_markdown_impl.dart';
import '../shared/app_bottom_sheet.dart';
import 'research_tool_card_shell.dart';

class FetchWebpageToolResultCard extends StatelessWidget {
  const FetchWebpageToolResultCard({
    super.key,
    required this.result,
  });

  final ToolResult result;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final data = result.data;
    final url = (data['url'] ?? '').toString().trim();
    final host = _hostFromData(data, url);
    final prompt = (data['prompt'] ?? '').toString().trim();
    final preview =
        (data['resultPreview'] ?? data['processedContent'] ?? result.summary)
            .toString()
            .trim();

    return ResearchToolCardShell(
      toolName: result.toolName,
      actionLabel: '读取网页',
      primaryText: host,
      statusLabel: result.statusLabel,
      statusColor: resultStatusColor(context, result),
      compactSuccess: result.status == ToolExecutionStatus.success,
      detailHint: '查看详情',
      onTap: () => _showDetailsSheet(context, data: data, url: url),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (prompt.isNotEmpty)
            Text(
              prompt,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.captionStyle,
            ),
          if (preview.isNotEmpty) ...[
            if (prompt.isNotEmpty) SizedBox(height: spec.core.spacing.xxs),
            Text(
              readableWebpagePreview(preview),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(14, color: spec.secondaryText),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showDetailsSheet(
    BuildContext context, {
    required Map<String, dynamic> data,
    required String url,
  }) async {
    final gap = context.appThemeSpec.core.spacing;
    final selected = await showAppBottomSheet<Uri>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '网页详情',
      bodyPadding: EdgeInsets.fromLTRB(gap.lg, gap.xxs, gap.lg, gap.lg),
      body: SingleChildScrollView(
        child: Builder(
            builder: (sheet) => _buildExpandedContent(
                  sheet,
                  data: data,
                  url: url,
                )),
      ),
    );
    if (context.mounted && selected != null) {
      await openReaderLink(context, selected);
    }
  }

  Widget _buildExpandedContent(
    BuildContext context, {
    required Map<String, dynamic> data,
    required String url,
  }) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final title = readableWebpageTitle(data['title']);
    final prompt = (data['prompt'] ?? '').toString().trim();
    final preview = (data['resultPreview'] ?? '').toString().trim();
    final processedContent =
        (data['processedContent'] ?? readableWebpagePreview(preview))
            .toString()
            .trim();
    final finalUrl = (data['finalUrl'] ?? '').toString().trim();
    final redirectUrl = (data['redirectUrl'] ?? '').toString().trim();
    final rawExcerpt = (data['rawExcerpt'] ?? '').toString().trim();
    final failureReason = (data['failureReason'] ?? '').toString().trim();
    final destination = readerWebDestination(finalUrl.isEmpty ? url : finalUrl);
    final details = [
      if (prompt.isNotEmpty) _DetailLine('读取要求', prompt),
      if (title != null) _DetailLine('标题', title),
      if (_displayAddress(url) case final address?)
        _DetailLine('原始地址', address),
      if (finalUrl != url)
        if (_displayAddress(finalUrl) case final address?)
          _DetailLine('最终地址', address),
      if (_displayAddress(redirectUrl) case final address?)
        _DetailLine('跳转地址', address),
      if (rawExcerpt.isNotEmpty)
        _DetailLine('原始摘录', readableWebpagePreview(rawExcerpt)),
    ];
    final motion = spec.core.motion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (destination != null || title != null) ...[
          WebSourceTile(
            title: title ?? '',
            destination: destination,
            iconUri: destination == null
                ? null
                : sameOriginWebpageIcon(destination, data['iconUrl']),
            onOpen: (uri) => Navigator.pop(context, uri),
          ),
          SizedBox(height: gap.lg),
        ],
        if (failureReason.isNotEmpty) ...[
          Text(failureReason,
              style: context.uiType(14, color: spec.workflowWarning)),
          SizedBox(height: gap.xs),
        ],
        FlutterMarkdownImpl(
          data: processedContent.isEmpty ? result.summary : processedContent,
        ),
        if (details.isNotEmpty) ...[
          SizedBox(height: gap.sm),
          ExpansionTile(
            title: Text('来源与细节',
                style: context.uiType(14, weight: FontWeight.w500)),
            tilePadding: EdgeInsets.zero,
            minTileHeight: 44,
            shape: const Border(),
            collapsedShape: const Border(),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            expansionAnimationStyle: AnimationStyle(
              duration: context.motionDuration(motion.standard),
              curve: motion.easeOut,
              reverseCurve: motion.easeIn,
            ),
            children: details,
          ),
        ],
      ],
    );
  }

  // The tile opens the original destination. Keep private query values out of
  // the visible metadata, including when the user expands the details.
  String? _displayAddress(String address) {
    final uri = readerWebDestination(address);
    return uri == null ? null : '${uri.scheme}://${uri.authority}${uri.path}';
  }

  String _hostFromData(Map<String, dynamic> data, String url) {
    final host = (data['host'] ?? '').toString().trim();
    if (host.isNotEmpty) {
      return host;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null || parsed.host.trim().isEmpty) {
      return '网页';
    }
    return parsed.host.trim();
  }
}

class _DetailLine extends StatelessWidget {
  const _DetailLine(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.only(bottom: gap.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.captionStyle),
          SizedBox(height: gap.xxs),
          SelectableText(value, style: context.uiType(14)),
        ],
      ),
    );
  }
}
