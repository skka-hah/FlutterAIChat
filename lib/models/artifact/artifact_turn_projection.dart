import 'application_display.dart';
import 'application_runtime.dart';
import 'artifact_type.dart';

/// Presentation of an application reference in the conversation history.
enum ApplicationEntryState { current, earlier, replaced, unavailable }

/// Read-model snapshot for rendering one artifact reference inside a turn.
class ArtifactTurnProjection {
  final String artifactId;
  final String turnId;
  final String title;
  final ArtifactType type;

  /// Host-issued identity of a saved application. Absent for visualizations.
  final String? instanceId;

  /// Versioned runtime required by the saved application source.
  final ApplicationRuntime applicationRuntime;

  /// Presentation mode for the standalone application container.
  final ApplicationDisplayMode applicationDisplayMode;

  /// Preferred screen orientation while the application is in the foreground.
  final ApplicationOrientation applicationOrientation;

  /// Whether this entry describes a source modification.
  final bool isApplicationUpdate;

  /// Earlier entries remain visible in a compact form.
  final ApplicationEntryState applicationState;

  /// Explicit replacement to open from an older entry, when still available.
  final ArtifactTurnProjection? replacement;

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
    this.applicationRuntime = ApplicationRuntime.html,
    this.applicationDisplayMode = ApplicationDisplayMode.utility,
    this.applicationOrientation = ApplicationOrientation.auto,
    this.isApplicationUpdate = false,
    this.applicationState = ApplicationEntryState.current,
    this.replacement,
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

  /// Derive a timeline entry while retaining the host-issued identity.
  ArtifactTurnProjection withApplicationEntry({
    required String turnId,
    required int? messageId,
    required DateTime time,
    required bool isUpdate,
    required ApplicationEntryState state,
    ArtifactTurnProjection? replacement,
  }) =>
      ArtifactTurnProjection(
        artifactId: artifactId,
        turnId: turnId,
        title: title,
        type: type,
        instanceId: instanceId,
        applicationRuntime: applicationRuntime,
        applicationDisplayMode: applicationDisplayMode,
        applicationOrientation: applicationOrientation,
        groupId: groupId,
        description: description,
        uses: uses,
        providerCallId: providerCallId,
        sourcePath: sourcePath,
        source: null,
        sourceMessageId: messageId,
        createdAt: time,
        updatedAt: time,
        isApplicationUpdate: isUpdate,
        applicationState: state,
        replacement: replacement,
      );
}
