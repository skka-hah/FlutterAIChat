import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_definition.dart';
import '../tools/handlers/tool_search_tool_handler.dart';

/// Selects the subset of tools that should be visible to the planner for the
/// current user turn.
class PlannerToolExposureService {
  /// Returns whether [definition] should be deferred from the eager wire
  /// `tools[]` schema list when deferred discovery (`tool_search`) is active.
  static bool isDeferredTool(ToolDefinition definition) {
    return definition.isDeferredTool;
  }

  /// Main planner exposure entry: the planner consumes access snapshots rather
  /// than re-deriving blocked/confirmation semantics from ad-hoc inputs.
  ///
  /// Returns all policy-authorized visible tools (both eager and deferred).
  List<ToolAccessSnapshot> selectVisibleToolAccess({
    required String userInput,
    required List<ToolAccessSnapshot> allTools,
  }) {
    if (allTools.isEmpty) {
      return const [];
    }

    final seen = <String>{};
    return allTools
        .where((tool) => tool.isVisibleToPlanner)
        .where((tool) => seen.add(tool.definition.name))
        .toList(growable: false);
  }

  /// Selects the eager wire `tools[]` subset sent to the LLM.
  ///
  /// When `tool_search` is present among [visibleTools], deferred tools
  /// (`deferLoading == true` or `mcp__*`) are filtered out so the wire schema
  /// prefix stays compact and prompt-cache-stable across turns.
  ///
  /// When `tool_search` is absent (for example in narrow unit tests or
  /// specialized runners), all [visibleTools] are exposed eagerly.
  List<ToolAccessSnapshot> selectEagerPlannerToolAccess({
    required List<ToolAccessSnapshot> visibleTools,
  }) {
    if (visibleTools.isEmpty) {
      return const [];
    }
    final hasToolSearch = visibleTools.any(
      (tool) => tool.definition.name == ToolSearchToolHandler.toolName,
    );
    if (!hasToolSearch) {
      return visibleTools;
    }
    return visibleTools
        .where((tool) => !isDeferredTool(tool.definition))
        .toList(growable: false);
  }
}
