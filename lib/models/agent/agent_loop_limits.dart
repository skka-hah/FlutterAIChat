class AgentLoopLimits {
  /// Default limits for the interactive local chat, including compaction.
  static const localChat = AgentLoopLimits(
    maxIterations: 32,
    maxToolCallsPerTurn: 64,
    maxActiveDuration: Duration(minutes: 10),
  );

  /// Maximum planner rounds allowed for one user task before forcing a stop.
  final int? maxIterations;

  /// Maximum tool executions allowed over the user task and its continuations.
  final int? maxToolCallsPerTurn;

  /// Maximum number of consecutive failed tool executions before aborting.
  final int? maxConsecutiveFailures;

  /// Maximum wall-clock duration allowed for a single turn.
  final Duration? maxDuration;

  /// Maximum time in one active attempt, excluding time waiting for the user.
  final Duration? maxActiveDuration;

  /// Parallel lookup decisions per input, independent of non-web work.
  final int maxWebLookupRounds;

  /// Allowance for requests that explicitly call for in-depth research.
  final int maxExtendedWebLookupRounds;

  const AgentLoopLimits({
    this.maxWebLookupRounds = 2,
    this.maxExtendedWebLookupRounds = 12,
    this.maxIterations,
    this.maxToolCallsPerTurn,
    this.maxConsecutiveFailures,
    this.maxDuration,
    this.maxActiveDuration,
  })  : assert(maxWebLookupRounds >= 0),
        assert(maxExtendedWebLookupRounds >= maxWebLookupRounds);
}
