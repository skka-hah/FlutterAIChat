import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/context_window_cache_provider.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_status_indicator.dart';

/// Token-weighted cache reads for recently completed planner requests.
class ContextWindowCacheUsage extends ConsumerWidget {
  const ContextWindowCacheUsage({super.key, required this.groupId});

  /// Saved local conversation that owns the open details route.
  final int groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cache = ref.watch(contextWindowCacheStatsProvider(groupId));
    final gap = context.appThemeSpec.core.spacing;
    final (value, detail) = cache.when(
      data: (projection) {
        final summary = projection.summary;
        final ratio = summary.tokenHitRate;
        if (summary.totalRequests == 0) {
          return ('暂无', projection.warningMessage);
        }
        final sample = '本对话最近 ${summary.totalRequests} 次规划';
        if (ratio == null) {
          return (
            summary.requestsWithCacheUsage == 0 ? '未报告' : '用量不完整',
            sample,
          );
        }
        return (
          ratio > 0 && ratio < 0.001
              ? '<0.1%'
              : '${(ratio * 100).toStringAsFixed(1)}%',
          '$sample · 已报告输入中 ${summary.hitInputTokens} / '
              '${summary.totalInputTokens} tokens 从缓存读取',
        );
      },
      loading: () => (null, null),
      error: (_, __) => ('暂无', '暂时无法读取本机缓存用量'),
    );

    return Padding(
      padding: EdgeInsets.only(top: gap.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: gap.sm,
            runSpacing: gap.xxs,
            children: [
              Text('缓存命中率', style: context.sectionTitle),
              if (value != null)
                Text(value, style: context.uiType(14, weight: FontWeight.w600))
              else
                const AppStatusIndicator(
                  phase: AppStatusPhase.running,
                  label: '正在读取缓存用量',
                ),
            ],
          ),
          if (detail != null) ...[
            SizedBox(height: gap.xxs),
            Text(detail, style: context.captionStyle),
          ],
        ],
      ),
    );
  }
}
