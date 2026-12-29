import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;

import '../../models/artifact/application_runtime.dart';
import '../../models/artifact/artifact_create_result.dart';
import '../../models/artifact/artifact_type.dart';
import '../workspace/workspace_binding_service.dart';

typedef ArtifactWorkspaceIdResolver = Future<String?> Function(int groupId);

/// File metadata used to validate an already decoded timeline document.
typedef ArtifactSourceVersion = ({
  int bytes,
  DateTime modified,
  DateTime changed
});

/// Stores each visual or application at its own editable workspace path.
class ArtifactFileStorageService {
  ArtifactFileStorageService({
    required Directory rootDirectory,
    ArtifactWorkspaceIdResolver? workspaceIdResolver,
    WorkspaceBindingService? workspaceBindingService,
  })  : _rootDirectory = rootDirectory,
        _workspaceIdResolver =
            workspaceIdResolver ?? _defaultWorkspaceIdResolver,
        _workspaceBindingService =
            workspaceBindingService ?? WorkspaceBindingService();

  final Directory _rootDirectory;
  final ArtifactWorkspaceIdResolver _workspaceIdResolver;
  final WorkspaceBindingService _workspaceBindingService;

  Directory get rootDirectory => _rootDirectory;

  Future<void> ensureReady() {
    return rootDirectory.create(recursive: true);
  }

  /// Preferred filename. A successful save reports its actual [ArtifactCreateResult.sourcePath].
  String relativePathFor({
    required String workspaceId,
    required String artifactId,
    required ArtifactType type,
    ApplicationRuntime? applicationRuntime,
  }) {
    final extension = applicationRuntime?.extension ?? '.${type.wireValue}';
    return path.posix.join(
      '/workspaces',
      workspaceId,
      'artifacts',
      '$artifactId$extension',
    );
  }

  /// Reserve a fresh filename even when another conversation uses this ID.
  /// Earlier cards keep reading the paths recorded in their own tool results.
  /// [independentPath] also avoids reusing a deleted application's filename.
  /// The random suffix is separate from its private storage identity.
  /// [applicationRuntime] selects the saved application's source extension.
  /// [commitGuard] rejects a late save before it can report a source path.
  Future<ArtifactCreateResult> saveArtifactSource({
    required int groupId,
    required String artifactId,
    required String title,
    required ArtifactType type,
    required String source,
    List<String> warnings = const <String>[],
    bool independentPath = false,
    ApplicationRuntime? applicationRuntime,
    void Function()? commitGuard,
  }) async {
    await ensureReady();
    final workspaceId = _workspaceBindingService
        .resolveWorkspaceId(await _workspaceIdResolver(groupId))
        .workspaceId;
    final bytes = utf8.encode(source);
    var stem = artifactId;
    if (independentPath) {
      final random = Random.secure();
      final suffix =
          base64Url.encode(List.generate(12, (_) => random.nextInt(256)));
      // A dot cannot occur in the ID of a regular visualization.
      stem = '$artifactId.$suffix';
      if (applicationRuntime == ApplicationRuntime.react18) stem += '.app';
    }
    for (var version = 1;; version++) {
      final relativePath = relativePathFor(
        workspaceId: workspaceId,
        artifactId: version == 1 ? stem : '$stem-$version',
        type: type,
        applicationRuntime: applicationRuntime,
      );
      final file =
          File(path.join(rootDirectory.path, relativePath.substring(1)));
      if (version == 1) await file.parent.create(recursive: true);
      try {
        commitGuard?.call();
        // An existence check followed by a write can race another creator.
        await file.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        await file.writeAsBytes(bytes, flush: true);
        final version = independentPath
            ? (await file.stat()).modified.millisecondsSinceEpoch
            : null;
        commitGuard?.call();
        return ArtifactCreateResult(
          artifactId: artifactId,
          title: title,
          type: type,
          sourcePath: relativePath,
          bytes: bytes.length,
          modifiedAtMillis: version,
          warnings: warnings,
        );
      } catch (_) {
        await file.delete();
        rethrow;
      }
    }
  }

  File _sourceFile(String relativePath) {
    final normalized =
        relativePath.startsWith('/') ? relativePath.substring(1) : relativePath;
    return File(path.join(rootDirectory.path, normalized));
  }

  /// No version means the caller must read afresh. FileStat timestamps have
  /// millisecond precision, so don't retain a file still in its write tick.
  ArtifactSourceVersion? sourceVersionSync(String relativePath) {
    final stat = _sourceFile(relativePath).statSync();
    final now = DateTime.now().millisecondsSinceEpoch;
    if (stat.type != FileSystemEntityType.file ||
        stat.changed.millisecondsSinceEpoch >= now ||
        stat.modified.millisecondsSinceEpoch >= now) {
      return null;
    }
    return (bytes: stat.size, modified: stat.modified, changed: stat.changed);
  }

  Future<String> readArtifactSource(String relativePath) =>
      _sourceFile(relativePath).readAsString();

  String readArtifactSourceSync(String relativePath) =>
      _sourceFile(relativePath).readAsStringSync();

  static Future<String?> _defaultWorkspaceIdResolver(int groupId) async {
    return null;
  }
}
