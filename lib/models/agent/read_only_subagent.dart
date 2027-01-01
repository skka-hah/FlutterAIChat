/// Capability profile defining which read-only tools a subagent may use.
enum ReadOnlySubagentProfile {
  /// Reads explicitly nominated files in the current workspace.
  workspaceFiles('workspace_files'),

  /// Discovers and reads files within the current workspace via LS/Glob/Grep/Read.
  workspaceExplore('workspace_explore'),

  /// Searches and reads public webpages via web_search and fetch_webpage.
  webResearch('web_research');

  const ReadOnlySubagentProfile(this.wireName);

  final String wireName;

  static ReadOnlySubagentProfile? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireName == normalized) return value;
    }
    return null;
  }
}

/// Verified webpage actually fetched with readable content by a subagent.
class ReadOnlySubagentWebSource {
  const ReadOnlySubagentWebSource({
    required this.url,
    this.finalUrl,
    this.title,
    this.iconUrl,
  });

  final String url;
  final String? finalUrl;
  final String? title;
  final String? iconUrl;

  String get effectiveUrl {
    final resolved = finalUrl?.trim();
    if (resolved != null && resolved.isNotEmpty) return resolved;
    return url;
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        if (finalUrl != null && finalUrl!.trim().isNotEmpty)
          'finalUrl': finalUrl!.trim(),
        if (title != null && title!.trim().isNotEmpty) 'title': title!.trim(),
        if (iconUrl != null && iconUrl!.trim().isNotEmpty)
          'iconUrl': iconUrl!.trim(),
      };
}

/// One independent assignment and its bounded read-only capability scope.
class ReadOnlySubagentTask {
  ReadOnlySubagentTask({
    required this.goal,
    required this.context,
    List<String> paths = const <String>[],
    this.profile = ReadOnlySubagentProfile.workspaceFiles,
  }) : paths = List.unmodifiable(paths);

  /// Independent objective assigned by the parent planner.
  final String goal;

  /// Bounded facts selected by the parent for this assignment.
  final String context;

  /// Exact agent paths eligible for reads (required for [workspaceFiles],
  /// optional starting hints for [workspaceExplore]).
  final List<String> paths;

  /// Read-only capability profile granted to this child attempt.
  final ReadOnlySubagentProfile profile;
}

/// Bounded terminal output returned to the owning turn.
class ReadOnlySubagentResult {
  const ReadOnlySubagentResult({
    required this.status,
    this.goal = '',
    this.profile = ReadOnlySubagentProfile.workspaceFiles,
    this.answer = '',
    this.sources = const <String>[],
    this.webSources = const <ReadOnlySubagentWebSource>[],
    this.toolCalls = 0,
    this.elapsedMs = 0,
    this.modelUsed = '',
    this.usedSideModel = false,
  });

  /// Execution status such as completed, failed, cancelled or timed_out.
  final String status;

  /// Concise objective assigned to this child.
  final String goal;

  /// Capability profile executed by this child.
  final ReadOnlySubagentProfile profile;

  /// Findings the parent can use in its own answer.
  final String answer;

  /// Workspace paths actually read successfully in this child attempt.
  final List<String> sources;

  /// Web pages actually fetched with readable content in this child attempt.
  final List<ReadOnlySubagentWebSource> webSources;

  /// Total tool calls executed by this child attempt.
  final int toolCalls;

  /// Wall-clock duration in milliseconds for this child attempt.
  final int elapsedMs;

  /// Resolved model identifier used by this child attempt.
  final String modelUsed;

  /// Whether this child routed to the session's bound side model.
  final bool usedSideModel;

  Map<String, dynamic> toJson() => {
        'status': status,
        if (goal.isNotEmpty) 'goal': goal,
        'profile': profile.wireName,
        if (answer.isNotEmpty) 'answer': answer,
        if (sources.isNotEmpty) 'sources': sources,
        if (webSources.isNotEmpty)
          'webSources': [for (final page in webSources) page.toJson()],
        if (toolCalls > 0) 'toolCalls': toolCalls,
        if (elapsedMs > 0) 'elapsedMs': elapsedMs,
        if (modelUsed.isNotEmpty) 'modelUsed': modelUsed,
        if (usedSideModel) 'usedSideModel': true,
      };
}

/// Model routing strategy for read-only subagents.
enum ReadOnlySubagentModelMode {
  /// Always use the parent turn's bound model.
  parent('parent'),

  /// Prefer the session's bound side model when available, else fall back to
  /// the parent turn's bound model.
  preferSide('prefer_side');

  const ReadOnlySubagentModelMode(this.wireName);

  final String wireName;
}

/// Local preference for the maximum number of in-flight child tasks.
const readOnlySubagentParallelismKey = 'agent.subagent.max_parallel';

/// Local preference for subagent model routing (`parent` or `prefer_side`).
const readOnlySubagentModelModeKey = 'agent.subagent.model_mode';

/// Settings store scalar values as strings. Use two slots by default.
int resolveReadOnlySubagentParallelism(Object? raw) =>
    raw == 1 || raw == '1' ? 1 : 2;

/// Resolves the preferred subagent model routing strategy.
ReadOnlySubagentModelMode resolveReadOnlySubagentModelMode(Object? raw) {
  if (raw is String &&
      raw.trim().toLowerCase() == ReadOnlySubagentModelMode.preferSide.wireName) {
    return ReadOnlySubagentModelMode.preferSide;
  }
  return ReadOnlySubagentModelMode.parent;
}
