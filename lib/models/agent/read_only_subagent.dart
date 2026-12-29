/// One independent assignment and its explicit workspace read scope.
class ReadOnlySubagentTask {
  ReadOnlySubagentTask({
    required this.goal,
    required this.context,
    required List<String> paths,
  }) : paths = List.unmodifiable(paths);

  /// Independent objective assigned by the parent planner.
  final String goal;

  /// Bounded facts selected by the parent for this assignment.
  final String context;

  /// Exact agent paths eligible for reads in this assignment.
  final List<String> paths;
}

/// Bounded terminal output returned to the owning turn.
class ReadOnlySubagentResult {
  const ReadOnlySubagentResult({
    required this.status,
    this.answer = '',
    this.sources = const [],
  });

  /// Execution status such as completed, failed, cancelled or timed_out.
  final String status;

  /// Findings the parent can use in its own answer.
  final String answer;

  /// Workspace paths actually read successfully in this child attempt.
  final List<String> sources;

  Map<String, dynamic> toJson() => {
        'status': status,
        if (answer.isNotEmpty) 'answer': answer,
        if (sources.isNotEmpty) 'sources': sources,
      };
}

/// Local preference for the maximum number of in-flight child tasks.
const readOnlySubagentParallelismKey = 'agent.subagent.max_parallel';

/// Settings store scalar values as strings. Use two slots by default.
int resolveReadOnlySubagentParallelism(Object? raw) =>
    raw == 1 || raw == '1' ? 1 : 2;
