import '../../models/artifact/application_runtime.dart';

/// Check the location and extension of an application source. Given a saved
/// runtime, require its exact extension. Ownership is verified separately.
bool isApplicationSourcePath(Object? path, {ApplicationRuntime? runtime}) {
  if (path is! String || path.contains('\\') || path.contains('\x00')) {
    return false;
  }
  final parts = path.split('/');
  if (parts.length != 5 ||
      parts.first.isNotEmpty ||
      parts[1] != 'workspaces' ||
      parts[2].isEmpty ||
      parts[2] == '.' ||
      parts[2] == '..' ||
      parts[3] != 'artifacts') {
    return false;
  }
  final filename = parts.last;
  return (runtime == null ? ApplicationRuntime.values : [runtime]).any(
    (candidate) =>
        filename.length > candidate.extension.length &&
        filename.endsWith(candidate.extension),
  );
}

/// Host-issued JSX filenames need a saved owning application to be edited.
bool isManagedReactApplicationSource(String path) =>
    isApplicationSourcePath(path, runtime: ApplicationRuntime.react18) &&
    _managedReactName.hasMatch(path.split('/').last);

final _managedReactName =
    RegExp(r'^[a-z0-9-]{1,40}\.[A-Za-z0-9_-]{16}\.app(?:-\d+)?\.jsx$');
