import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/debug/llm_cache_request_record.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_bucket.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';

/// Recent model cache usage reported on this device, across conversations.
class ModelCachePanel extends StatelessWidget {
  const ModelCachePanel({
    super.key,
    required this.projection,
    this.showCacheStrategy = false,
  });

  /// The latest read of local cache request traces.
  final DebugCachePanelProjection? projection;

  /// Includes the app's per-request cache strategy in debug inspection.
  final bool showCacheStrategy;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final data = projection;
    final records = data?.recentRequests ?? const <LlmCacheRequestRecord>[];
    final count = data?.summary.totalRequests ?? 0;
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.md, gap.lg, gap.xl),
      itemCount: records.length + 1,
      itemBuilder: (context, index) {
        if (index > 0) {
          return _CacheRequestRow(
            record: records[index - 1],
            showCacheStrategy: showCacheStrategy,
          );
        }
        if (data == null || count == 0) {
          return Text(
            data?.warningMessage ?? '暂无模型请求记录。完成一次本地对话后刷新查看。',
            style: context.uiType(14),
          );
        }
        final summary = data.summary;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('本机最近 $count 个已完成的模型请求', style: context.sectionTitle),
            if (data.warningMessage case final warning?) ...[
              SizedBox(height: gap.xs),
              Text(warning, style: context.uiType(14)),
            ],
            SizedBox(height: gap.md),
            _SummaryRow(label: '缓存读取占比', value: _percent(summary.tokenHitRate)),
            if (summary.tokenHitRate != null)
              _SummaryRow(
                label: '读取 / 输入令牌',
                value:
                    '${summary.hitInputTokens} / ${summary.totalInputTokens}',
              ),
            _SummaryRow(
                label: '请求命中率', value: _percent(summary.requestHitRate)),
            _SummaryRow(
              label: '报告缓存读取的请求',
              value: '${summary.requestsWithCacheUsage} / $count',
            ),
            if (data.bucketsByPurpose.isNotEmpty) ...[
              SizedBox(height: gap.lg),
              Text('按请求用途', style: context.sectionTitle),
              for (final bucket in data.bucketsByPurpose)
                _BucketRow(label: _purposeLabel(bucket.key), bucket: bucket),
            ],
            if (data.bucketsByApiStyle.isNotEmpty) ...[
              SizedBox(height: gap.lg),
              Text('按接口协议', style: context.sectionTitle),
              for (final bucket in data.bucketsByApiStyle)
                _BucketRow(label: _apiLabel(bucket.key), bucket: bucket),
            ],
            if (records.isNotEmpty) ...[
              SizedBox(height: gap.lg),
              Text('请求明细', style: context.sectionTitle),
              SizedBox(height: gap.xs),
            ],
          ],
        );
      },
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: gap.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: context.uiType(14))),
          SizedBox(width: gap.sm),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: context.uiType(14, weight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _BucketRow extends StatelessWidget {
  const _BucketRow({required this.label, required this.bucket});

  final String label;
  final LlmCacheStatsBucket bucket;

  @override
  Widget build(BuildContext context) {
    final summary = bucket.summary;
    final details = '读取 ${_percent(summary.tokenHitRate)} · '
        '${summary.requestsWithCacheUsage}/${summary.totalRequests} 请求有数据';
    return _SummaryRow(label: label, value: details);
  }
}

class _CacheRequestRow extends StatelessWidget {
  const _CacheRequestRow({
    required this.record,
    required this.showCacheStrategy,
  });

  final LlmCacheRequestRecord record;
  final bool showCacheStrategy;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final body = context.uiType(14);
    final caption = context.uiType(13);
    final prefix = _prefixDescription(record.prefixChange);
    final strategy = showCacheStrategy ? record.cacheStrategy : null;
    final hit = record.hitInputTokens;
    final status = switch (hit) {
      null => '未报告',
      0 => '零命中',
      _ => '命中',
    };
    final input = record.totalInputTokens;
    final estimate = record.estimatedInputTokens;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 1),
        Padding(
          padding: EdgeInsets.symmetric(vertical: gap.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${_purposeLabel(record.purpose)} · $status',
                style: context.uiType(14, weight: FontWeight.w600),
              ),
              SizedBox(height: gap.xxs),
              Text(
                [
                  if (record.modelName case final model?) model,
                  _apiLabel(record.apiStyle),
                  _formatTimestamp(record.timestamp),
                  if (record.totalMs case final elapsed?) '$elapsed ms',
                ].join(' · '),
                style: caption,
              ),
              SizedBox(height: gap.xs),
              Wrap(
                spacing: gap.md,
                runSpacing: gap.xxs,
                children: [
                  Text(
                    input == null && estimate != null && estimate > 0
                        ? '输入约 $estimate'
                        : '输入 ${input ?? '—'}',
                    style: body,
                  ),
                  Text('读取 ${hit ?? '—'}', style: body),
                  if (record.cacheWriteInputTokens case final write?)
                    Text('写入 $write', style: body),
                  if (record.uncachedInputTokens case final uncached?)
                    Text(
                      (record.cacheWriteInputTokens ?? 0) > 0
                          ? '未读取 $uncached（含写入）'
                          : '未读取 $uncached',
                      style: body,
                    ),
                  if (record.outputTokens case final output?)
                    Text('输出 $output', style: body),
                ],
              ),
              if (prefix != null) ...[
                SizedBox(height: gap.xs),
                Text(
                  [
                    '请求对比（工具、指令、上下文）',
                    switch (record.prefixScope) {
                      'sameTurn' => '同轮',
                      'nextTurn' => '跨轮',
                      _ => null,
                    },
                    prefix,
                    if (record.sharedContextItems != null &&
                        record.previousContextItems != null)
                      '相同上下文项 ${record.sharedContextItems}/${record.previousContextItems}',
                  ].nonNulls.join(' · '),
                  style: caption,
                ),
              ],
              if (strategy != null ||
                  record.turnId != null ||
                  record.requestId != null) ...[
                SizedBox(height: gap.xxs),
                Text(
                  [
                    if (strategy != null) '缓存策略 $strategy',
                    if (record.turnId case final turn?) '轮次 #$turn',
                    if (record.requestId case final request?) '请求 $request',
                  ].join(' · '),
                  style: caption,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

String _percent(double? value) =>
    value == null ? '未报告' : '${(value * 100).toStringAsFixed(1)}%';

String _purposeLabel(String? purpose) => switch (purpose) {
      'planner' => 'Agent 规划',
      'summary' => '会话摘要',
      'webpageProcessing' => '网页处理',
      'sideTask' => '辅助任务',
      _ => '用途未记录',
    };

String _apiLabel(String? api) => switch (api) {
      'chatCompletions' => 'Chat Completions',
      'responses' => 'Responses',
      'anthropicMessages' => 'Anthropic Messages',
      _ => '协议未记录',
    };

String? _prefixDescription(String? change) => switch (change) {
      'firstSample' => '暂无前序请求可比较',
      'tools' => '工具或工具设置变化',
      'system' => '系统指令变化',
      'context' => '上下文前缀变化',
      'appendOnly' => '上下文仅追加',
      'same' => '已比较内容相同',
      'comparisonLimit' => '超出前缀比较范围',
      _ => null,
    };

String _formatTimestamp(DateTime timestamp) {
  final local = timestamp.toLocal();
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${pad(local.month)}-${pad(local.day)} '
      '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
}
