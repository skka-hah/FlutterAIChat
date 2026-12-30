import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/debug/debug_cache_panel_projection.dart';
import '../services/debug/llm_cache_stats_service.dart';

/// The context details route reads one snapshot for its owning conversation.
final contextWindowCacheStatsProvider =
    FutureProvider.autoDispose.family<DebugCachePanelProjection, int>(
  (ref, groupId) =>
      LlmCacheStatsService().readRecentPlannerStatsForGroup(groupId),
);
