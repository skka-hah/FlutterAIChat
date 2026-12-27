import 'artifact_type.dart';

/// Read-model snapshot for rendering one artifact reference inside a turn.
class ArtifactTurnProjection {
  final String artifactId;
  final String turnId;
  final String title;
  final ArtifactType type;

  /// Host-issued identity of a saved application. Absent for visualizations.
  final String? instanceId;

  /// Conversation owning the application and its return-to-chat actions.
  final int? groupId;

  /// Short purpose displayed under the application title.
  final String? description;

  /// SDK modules declared by the successful creation result.
  final List<String> uses;

  /// Only saved applications can be opened in the standalone host.
  bool get isApplication => instanceId != null;

  /// Provider-native tool call id used to pair runtime preview and the
  /// persisted artifact result for the same create_visualization execution.
  final String? providerCallId;

  /// Whether this projection comes from transient streaming tool arguments
  /// instead of the persisted create_visualization result.
  final bool isRuntimePreview;

  /// Current-turn photo references for the inert streaming host. Saved
  /// documents already contain their resolved URLs.
  final Map<String, String> photoUrls;
  final String sourcePath;

  /// Inline visualization source. Applications load their file only on open.
  final String? source;
  final int? sourceMessageId;
  final DateTime createdAt;
  final DateTime updatedAt;

  const ArtifactTurnProjection({
    required this.artifactId,
    required this.turnId,
    required this.title,
    required this.type,
    this.instanceId,
    this.groupId,
    this.description,
    this.uses = const [],
    this.providerCallId,
    this.isRuntimePreview = false,
    this.photoUrls = const {},
    required this.sourcePath,
    required this.source,
    required this.createdAt,
    required this.updatedAt,
    this.sourceMessageId,
  });
}
