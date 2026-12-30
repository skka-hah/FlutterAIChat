import 'package:flutter/material.dart';

import '../../models/session/context_usage_category.dart';
import '../../models/session/context_usage_top_item.dart';
import '../../models/session/context_window_segment.dart';
import '../../models/session/context_window_snapshot.dart';
import '../../tools/core/tool_display_names.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../theme/app_theme_spec.dart';

/// A single scrollable breakdown of the selected model's estimated usage.
class ContextWindowBottomSheet extends StatelessWidget {
  const ContextWindowBottomSheet({
    super.key,
    required this.snapshot,
    this.cacheUsage,
  });

  /// Captured when opening the sheet. Categories and totals share this snapshot.
  final ContextWindowSnapshot snapshot;

  /// Recent observed usage, displayed separately from the estimated window.
  final Widget? cacheUsage;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return ListView(
      key: const ValueKey('context-window-bottom-sheet'),
      shrinkWrap: true,
      padding: EdgeInsets.fromLTRB(gap.xl, gap.xxs, gap.xl, gap.xl),
      children: [
        _Overview(snapshot: snapshot),
        if (cacheUsage case final usage?) usage,
        if (snapshot.categories.isNotEmpty) ...[
          const _SectionTitle('分类占用'),
          for (final category in snapshot.categories)
            _UsageRow(
              label: category.label,
              tokens: category.estimatedTokens,
              ratio: category.shareOfTotalWindow,
              color: _categoryColor(spec, category.type),
            ),
        ],
        if (snapshot.topItems.isNotEmpty) ...[
          const _SectionTitle('占用较多的结果'),
          for (final item in snapshot.topItems)
            _UsageRow(
              label: _itemLabel(item),
              tokens: item.estimatedTokens,
              ratio: item.shareOfTotalWindow,
            ),
        ],
        SizedBox(height: gap.md),
        _TechnicalDetails(snapshot: snapshot),
      ],
    );
  }
}

// Keep searches and titles intact. A page URL may contain signed query fields
// or credentials which don't belong on screen or in the accessibility tree.
String _itemLabel(ContextUsageTopItem item) {
  final tool = resolveToolDisplayName(item.toolName);
  var label = item.objectLabel.trim();
  if (item.toolName == 'fetch_webpage') {
    final uri = Uri.tryParse(label);
    if (uri != null && uri.hasAuthority && uri.host.isNotEmpty) {
      label = '${uri.host}${uri.path}';
    }
  }
  return label.isEmpty ? tool : '$tool · $label';
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.only(top: gap.lg, bottom: gap.xxs),
      child: Semantics(
          header: true, child: Text(title, style: context.sectionTitle)),
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview({required this.snapshot});
  final ContextWindowSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final percent = (snapshot.totalWindowUsageRatio * 100).round();
    final remaining =
        (snapshot.maxContextTokens - snapshot.totalEstimatedInputTokens)
            .clamp(0, snapshot.maxContextTokens);
    final reserve = 1 - _resolveTriggerRatio(snapshot);
    final label = Text('$percent%',
        semanticsLabel: '上下文已用 $percent%',
        style: context.uiType(32, weight: FontWeight.w600));
    final budget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
            '${_formatCompactTokens(snapshot.totalEstimatedInputTokens)} / '
            '${_formatCompactTokens(snapshot.maxContextTokens)} tokens',
            style: context.uiType(14, weight: FontWeight.w500)),
        SizedBox(height: gap.xxs),
        Text('剩余 ${_formatCompactTokens(remaining)}',
            style: context.captionStyle),
      ],
    );
    final grid = _UsageGrid(snapshot: snapshot);
    return Container(
      padding: EdgeInsets.all(gap.lg),
      decoration: BoxDecoration(
        color: spec.assistantSurface,
        borderRadius: BorderRadius.circular(spec.core.radius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(snapshot.modelName,
              style: context.uiType(14, weight: FontWeight.w600)),
          SizedBox(height: gap.xs),
          LayoutBuilder(builder: (context, constraints) {
            final large = constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(152) +
                    _UsageGrid.extent +
                    gap.md;
            if (large) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: gap.xs,
                    runSpacing: gap.xs,
                    children: [label, grid],
                  ),
                  SizedBox(height: gap.xs),
                  budget,
                ],
              );
            }
            return Row(children: [
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [label, SizedBox(height: gap.xs), budget],
              )),
              SizedBox(width: gap.md),
              grid,
            ]);
          }),
          if (reserve > 0) ...[
            SizedBox(height: gap.md),
            Row(children: [
              Icon(Icons.close_rounded, color: spec.secondaryText, size: 14),
              SizedBox(width: gap.xxs),
              Expanded(
                  child: Text('压缩预留区 ${_formatPercent(reserve)}',
                      style: context.captionStyle)),
            ]),
          ],
        ],
      ),
    );
  }
}

/// The labels below the chart already expose all numbers to screen readers.
/// One painted grid avoids 100 separate layout and accessibility nodes.
class _UsageGrid extends StatelessWidget {
  const _UsageGrid({required this.snapshot});
  final ContextWindowSnapshot snapshot;
  static const extent = 108.0;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return CustomPaint(
      key: const ValueKey('context-usage-grid'),
      size: const Size.square(extent),
      painter: _GridPainter(spec, snapshot),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter(this.spec, this.snapshot);
  final AppThemeSpec spec;
  final ContextWindowSnapshot snapshot;

  @override
  void paint(Canvas canvas, Size size) {
    final trigger = (_resolveTriggerRatio(snapshot) * 100).ceil();
    // Round cumulative boundaries, keeping the filled cell count equal to
    // the displayed percent even if estimated category totals differ.
    final used = (snapshot.totalWindowUsageRatio * 100).round().clamp(0, 100);
    final categories = snapshot.categories;
    final total =
        categories.fold<int>(0, (sum, entry) => sum + entry.estimatedTokens);
    final palette = spec.semantic.chart;
    final colors = List<Color>.filled(100, palette.grid);
    if (total > 0) {
      var sum = 0;
      var start = 0;
      for (final category in categories) {
        sum += category.estimatedTokens;
        final end = (sum / total * used).round().clamp(start, used);
        colors.fillRange(start, end, _categoryColor(spec, category.type));
        start = end;
      }
    } else {
      colors.fillRange(0, used, palette.series1);
    }
    const gap = 2.0;
    final edge = (size.shortestSide - gap * 9) / 10;
    if (edge <= 0) return;
    final fill = Paint();
    final mark = Paint()
      ..color = spec.primaryText.withValues(alpha: .46)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = edge * .12;
    for (var index = 0; index < colors.length; index++) {
      final rect = Rect.fromLTWH((index % 10) * (edge + gap),
          (index ~/ 10) * (edge + gap), edge, edge);
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(edge * .3)),
          fill..color = colors[index]);
      if (index >= trigger) {
        final cross = rect.deflate(edge * .28);
        canvas.drawLine(cross.topLeft, cross.bottomRight, mark);
        canvas.drawLine(cross.bottomLeft, cross.topRight, mark);
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) =>
      spec != oldDelegate.spec || snapshot != oldDelegate.snapshot;
}

class _UsageRow extends StatelessWidget {
  const _UsageRow(
      {required this.label,
      required this.tokens,
      required this.ratio,
      this.color});
  final String label;
  final int tokens;
  final double ratio;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final accent = color;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: gap.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: gap.xs,
            runSpacing: gap.xxs,
            children: [
              Text(label, style: context.uiType(14, weight: FontWeight.w500)),
              Text('${_formatCompactTokens(tokens)}   ${_formatPercent(ratio)}',
                  style: context.uiType(13, color: spec.secondaryText)),
            ],
          ),
          if (accent != null) ...[
            SizedBox(height: gap.xs),
            ExcludeSemantics(
              child: LinearProgressIndicator(
                value: ratio.clamp(0.0, 1.0),
                color: accent,
                backgroundColor: spec.structuredSurface,
                minHeight: 5,
                borderRadius: BorderRadius.circular(spec.core.radius.pill),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TechnicalDetails extends StatelessWidget {
  const _TechnicalDetails({required this.snapshot});
  final ContextWindowSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(spec.core.radius.md));
    final duration = context.motionDuration(spec.core.motion.standard);
    return ExpansionTile(
      shape: shape,
      collapsedShape: shape,
      backgroundColor: spec.assistantSurface,
      collapsedBackgroundColor: spec.assistantSurface,
      tilePadding: EdgeInsets.symmetric(horizontal: gap.md),
      childrenPadding: EdgeInsets.fromLTRB(gap.md, 0, gap.md, gap.md),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      expansionAnimationStyle:
          AnimationStyle(duration: duration, reverseDuration: duration),
      iconColor: spec.secondaryText,
      collapsedIconColor: spec.secondaryText,
      title: Text('技术细节', style: context.uiType(14, weight: FontWeight.w600)),
      children: [
        _DetailLine(
            '输入量占自动压缩阈值', _formatPercent(snapshot.plannerInputUsageRatio)),
        _DetailLine('总窗口占比', _formatPercent(snapshot.totalWindowUsageRatio)),
        _DetailLine(
            '有效输入占比', _formatPercent(snapshot.effectiveInputUsageRatio)),
        _DetailLine(
            '估算输入量', _formatCompactTokens(snapshot.totalEstimatedInputTokens)),
        _DetailLine(
            '自动压缩阈值', _formatCompactTokens(snapshot.autoCompactTriggerTokens)),
        _DetailLine('窗口上限', _formatCompactTokens(snapshot.maxContextTokens)),
        _DetailLine(
            '有效输入预算', _formatCompactTokens(snapshot.effectiveInputBudget)),
        _DetailLine('已压缩历史', snapshot.didCompactHistory ? '是' : '否'),
        _DetailLine('摘要覆盖至轮次', '${snapshot.snapshotCoveredUntilTurnId ?? '—'}'),
        _DetailLine('近期已完成轮次', '${snapshot.recentCompletedTurnCount}'),
        for (final visible in [true, false])
          if (snapshot.segments
              .any((segment) => segment.isPlannerVisible == visible)) ...[
            SizedBox(height: gap.md),
            Text(visible ? '模型输入' : '预留与剩余空间',
                style: context.uiType(14, weight: FontWeight.w600)),
            Text('占总窗口 / 占有效输入预算', style: context.captionStyle),
            for (final segment in snapshot.segments)
              if (segment.isPlannerVisible == visible)
                _DetailLine(
                    _segmentLabel(segment.type),
                    '${_formatPercent(segment.shareOfTotalWindow)} / '
                    '${_formatPercent(segment.shareOfEffectiveInput)}'),
          ],
      ],
    );
  }
}

String _segmentLabel(ContextWindowSegmentType type) => switch (type) {
      ContextWindowSegmentType.systemPrompt => '系统提示',
      ContextWindowSegmentType.runtimeUserContext => '用户上下文',
      ContextWindowSegmentType.historySummary => '历史摘要',
      ContextWindowSegmentType.recentCompletedTurns => '近期对话',
      ContextWindowSegmentType.currentTurnTranscript => '本轮对话',
      ContextWindowSegmentType.reservedOutput => '回答预留',
      ContextWindowSegmentType.reasoningReserve => '推理预留',
      ContextWindowSegmentType.safetyMargin => '安全余量',
      ContextWindowSegmentType.freeHeadroom => '剩余可用空间',
    };

class _DetailLine extends StatelessWidget {
  const _DetailLine(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.only(top: gap.xs),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: gap.sm,
        children: [
          Text(label, style: context.captionStyle),
          Text(value, style: context.uiType(13, weight: FontWeight.w500)),
        ],
      ),
    );
  }
}

double _resolveTriggerRatio(ContextWindowSnapshot snapshot) {
  if (snapshot.maxContextTokens <= 0) {
    return 1.0;
  }
  final triggerWindowTokens =
      (snapshot.autoCompactTriggerTokens + snapshot.plannerReserveTokens)
          .clamp(0, snapshot.maxContextTokens);
  return (triggerWindowTokens / snapshot.maxContextTokens).clamp(0.0, 1.0);
}

Color _categoryColor(
  AppThemeSpec colors,
  ContextUsageCategoryType type,
) {
  switch (type) {
    case ContextUsageCategoryType.recentConversation:
      return colors.semantic.chart.series1;
    case ContextUsageCategoryType.toolResults:
      return colors.semantic.chart.series2;
    case ContextUsageCategoryType.historySummary:
      return colors.semantic.chart.series3;
    case ContextUsageCategoryType.systemSettings:
      return colors.semantic.chart.series5;
  }
}

String _formatPercent(double ratio) {
  return '${(ratio * 100).toStringAsFixed(1)}%';
}

String _formatCompactTokens(int tokens) {
  if (tokens >= 1000000) {
    final value = tokens / 1000000;
    return value >= 10
        ? '${value.toStringAsFixed(0)}m'
        : '${value.toStringAsFixed(1)}m';
  }
  if (tokens >= 1000) {
    final value = tokens / 1000;
    return value >= 100
        ? '${value.toStringAsFixed(0)}k'
        : '${value.toStringAsFixed(1)}k';
  }
  return '$tokens';
}
