import '../artifact/application_authoring_progress.dart';

/// Coarse single-line phase shown in the primary running status surface.
enum ActiveTurnStatusPhase {
  idle,

  /// The turn is waiting for an execution slot.
  queued,
  planning,

  /// The latest live content block is provider-supplied reasoning.
  thinking,
  awaitingConfirmation,
  executingTool,
  streamingResponse,
}

/// Declares which formal signal produced the active status presentation.
enum ActiveTurnStatusSourceKind {
  confirmation,
  toolEvent,
  runtimePreview,
  sendPhaseFallback,
}

/// One unified user-facing active-turn status consumed by both timeline and
/// floating status hosts.
class ActiveTurnStatusPresentation {
  const ActiveTurnStatusPresentation({
    required this.phase,
    required this.text,
    required this.turnId,
    required this.sourceKind,
    required this.allowFloating,
    this.sourceMessageId,
    this.toolName,
    this.startedAt,
    this.receivedCharacters,
    this.lastProgressAt,
    this.applicationProgress,
  });

  /// Coarse lifecycle stage currently visible to the user.
  final ActiveTurnStatusPhase phase;

  /// Single primary line of user-facing status copy.
  final String text;

  /// Stable turn identity for correlating the status with timeline content.
  final String turnId;

  /// Optional transcript message id that anchors the status in the timeline.
  final int? sourceMessageId;

  /// Tool name when the active status is driven by a tool-related phase.
  final String? toolName;

  /// Actual start of the current operation, when known.
  final DateTime? startedAt;

  /// Received tool-argument characters, not an estimate of completion.
  final int? receivedCharacters;

  /// Last nonempty content delta, never a heartbeat or view rebuild.
  final DateTime? lastProgressAt;

  /// Incremental metadata extracted while streaming `create_application`.
  final ApplicationAuthoringProgress? applicationProgress;

  /// Formal source category that produced this presentation.
  final ActiveTurnStatusSourceKind sourceKind;

  /// Whether this status is allowed to move into a floating host.
  final bool allowFloating;

  // A new text delta can recompute the status without changing the banner.
  @override
  bool operator ==(Object other) =>
      other is ActiveTurnStatusPresentation &&
      phase == other.phase &&
      text == other.text &&
      turnId == other.turnId &&
      sourceMessageId == other.sourceMessageId &&
      toolName == other.toolName &&
      startedAt == other.startedAt &&
      receivedCharacters == other.receivedCharacters &&
      lastProgressAt == other.lastProgressAt &&
      applicationProgress == other.applicationProgress &&
      sourceKind == other.sourceKind &&
      allowFloating == other.allowFloating;

  @override
  int get hashCode => Object.hash(
        phase,
        text,
        turnId,
        sourceMessageId,
        toolName,
        startedAt,
        receivedCharacters,
        lastProgressAt,
        applicationProgress,
        sourceKind,
        allowFloating,
      );
}
