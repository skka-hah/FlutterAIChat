class AgentLoopLimits {
  /// Maximum planner rounds allowed for one turn before forcing a stop.
  final int? maxIterations;

  /// Maximum completed tool executions allowed in a single turn.
  final int? maxToolCallsPerTurn;

  /// Maximum number of consecutive failed tool executions before aborting.
  final int? maxConsecutiveFailures;

  /// Maximum wall-clock duration allowed for a single turn.
  final Duration? maxDuration;

  /// Parallel lookup decisions per input, independent of non-web work.
  final int maxWebLookupRounds;

  /// Allowance for requests that explicitly call for in-depth research.
  final int maxExtendedWebLookupRounds;

  const AgentLoopLimits({
    this.maxWebLookupRounds = 4,
    this.maxExtendedWebLookupRounds = 12,
    this.maxIterations,
    this.maxToolCallsPerTurn,
    this.maxConsecutiveFailures,
    this.maxDuration,
  })  : assert(maxWebLookupRounds >= 0),
        assert(maxExtendedWebLookupRounds >= maxWebLookupRounds);
}
