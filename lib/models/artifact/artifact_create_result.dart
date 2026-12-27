import 'artifact_type.dart';

/// Structured outcome returned after persisting a visual or application source.
class ArtifactCreateResult {
  final String artifactId;
  final String title;
  final ArtifactType type;
  final String sourcePath;
  final int bytes;
  final List<String> warnings;

  /// Pairs with [bytes] to reject replacement files in shared workspaces.
  final int? modifiedAtMillis;

  const ArtifactCreateResult({
    required this.artifactId,
    required this.title,
    required this.type,
    required this.sourcePath,
    required this.bytes,
    this.modifiedAtMillis,
    this.warnings = const <String>[],
  });

  Map<String, dynamic> toJson() {
    return {
      'artifactId': artifactId,
      'title': title,
      'type': type.wireValue,
      'sourcePath': sourcePath,
      'bytes': bytes,
      if (modifiedAtMillis != null)
        'fileVersion': {
          'sizeBytes': bytes,
          'modifiedAtMillis': modifiedAtMillis
        },
      'warnings': warnings,
    };
  }
}
