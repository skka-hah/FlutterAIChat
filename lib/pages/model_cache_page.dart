import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/debug/debug_cache_panel_projection.dart';
import '../services/debug/llm_cache_stats_service.dart';
import '../theme/app_theme_context.dart';
import '../utils/logger.dart';
import '../widgets/debug/model_cache_panel.dart';
import '../widgets/settings/immersive_settings_scaffold.dart';
import '../widgets/settings/settings_activity.dart';
import '../widgets/shared/app_alert.dart';
import '../widgets/shared/app_toolbar_button.dart';

/// Local cache statistics are available when the host has a private log sink.
final modelCacheStatsServiceProvider = Provider<LlmCacheStatsService?>((ref) {
  return Logger.logFilePath == null ? null : LlmCacheStatsService();
});

final _recentCacheStatsProvider =
    FutureProvider.autoDispose<DebugCachePanelProjection?>((ref) async {
  return ref.watch(modelCacheStatsServiceProvider)?.readRecentStats();
});

/// Shows recent model-cache statistics from local transport events.
class ModelCachePage extends ConsumerWidget {
  const ModelCachePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(_recentCacheStatsProvider);
    final gap = context.appThemeSpec.core.spacing;
    final keepVisible = stats.hasValue && !stats.hasError;
    void refresh() => ref.invalidate(_recentCacheStatsProvider);

    return ImmersiveSettingsScaffold(
      title: '模型缓存',
      headerStyle: SettingsHeaderStyle.nested,
      headerStatus: stats.isRefreshing && keepVisible
          ? const SettingsActivity(label: '正在刷新缓存统计')
          : null,
      bodyPadding: EdgeInsets.only(
        top: ImmersiveSettingsScaffold.contentStartPadding(context,
            headerStyle: SettingsHeaderStyle.nested),
      ),
      trailing: AppToolbarButton(
        tooltip: '刷新缓存统计',
        icon: Icons.refresh_rounded,
        onPressed: stats.isLoading || stats.hasError ? null : refresh,
      ),
      body: SafeArea(
        top: false,
        child: stats.when(
          skipLoadingOnRefresh: keepVisible,
          loading: () => const Center(
            child: SettingsActivity(label: '正在读取缓存统计'),
          ),
          error: (_, __) => Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: gap.lg),
              child: AppAlert(
                message: '读取本机缓存统计失败',
                action: TextButton(
                  onPressed: refresh,
                  child: const Text('重试'),
                ),
              ),
            ),
          ),
          data: (projection) => ModelCachePanel(projection: projection),
        ),
      ),
    );
  }
}
