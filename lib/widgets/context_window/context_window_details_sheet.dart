import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/llm/api_protocol_resolver.dart';
import '../../models/llm/llm_config.dart';
import '../../providers/chat_model_selection_provider.dart';
import '../../providers/chat_providers.dart';
import '../../providers/context_window_cache_provider.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_alert.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_empty.dart';
import '../shared/app_status_indicator.dart';
import 'context_window_bottom_sheet.dart';
import 'context_window_cache_usage.dart';

/// Opens the read-only breakdown for the saved conversation that was tapped.
Future<void> showContextWindowDetails(
  BuildContext context, {
  required int groupId,
  required ChatModelSelection selection,
}) {
  final provider = selection.provider;
  final model = selection.model;
  // This is the already resolved selection. Opening details must not read or
  // normalize saved model settings, and token estimates need no credentials.
  LLMConfig? runtimeConfig;
  if (provider != null &&
      model != null &&
      Uri.tryParse(provider.baseUrl) != null) {
    final style = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    runtimeConfig = LLMConfig(
      apiKey: '',
      apiUrl: provider.baseUrl,
      model: model.id,
      apiStyle: style,
      additionalConfig: {
        'llm.selected_provider_id': provider.id,
        'llm.selected_base_url': provider.baseUrl,
        'llm.selected_api_style': style.name,
      },
      modelSettings: model,
      sessionReasoningEffort: selection.reasoningEffort,
    );
  }
  return showAppBottomSheet<void>(
    context: context,
    mode: AppBottomSheetMode.fixed80,
    title: '上下文用量',
    body: _ContextWindowDetails(
      inspection: (groupId: groupId, runtimeConfig: runtimeConfig),
    ),
  );
}

class _ContextWindowDetails extends ConsumerWidget {
  const _ContextWindowDetails({required this.inspection});

  final ContextWindowInspection inspection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOwner = ref.watch(currentGroupProvider.select(
      (group) => group?.id == inspection.groupId && group?.isLocal == true,
    ));
    final gap = context.appThemeSpec.core.spacing;
    Widget notice(Widget child, {Widget? cacheUsage}) => SingleChildScrollView(
          padding: EdgeInsets.all(gap.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(heightFactor: 1, child: child),
              if (cacheUsage != null) cacheUsage,
            ],
          ),
        );
    if (!isOwner) return notice(const AppEmpty(title: '当前会话已切换'));
    final provider = contextWindowSnapshotProvider(inspection);
    final cacheUsage = ContextWindowCacheUsage(
      stats: ref.watch(contextWindowCacheStatsProvider(inspection.groupId)),
    );
    return ref.watch(provider).when(
          skipLoadingOnReload: true,
          skipLoadingOnRefresh: false,
          data: (snapshot) => snapshot == null
              ? notice(
                  const AppEmpty(title: '暂无上下文用量'),
                  cacheUsage: cacheUsage,
                )
              : ContextWindowBottomSheet(
                  snapshot: snapshot,
                  cacheUsage: cacheUsage,
                ),
          error: (_, __) => notice(
            AppAlert(
              message: '暂时无法读取上下文用量',
              action: TextButton(
                onPressed: () => ref.invalidate(provider),
                child: const Text('重试'),
              ),
            ),
            cacheUsage: cacheUsage,
          ),
          loading: () => notice(
            const AppStatusIndicator(
              phase: AppStatusPhase.running,
              label: '正在计算上下文用量',
            ),
            cacheUsage: cacheUsage,
          ),
        );
  }
}
