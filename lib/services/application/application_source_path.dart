/// Only an HTML file in the artifact directory can be an application source.
/// Opening still requires the owning conversation's saved creation result.
bool isApplicationSourcePath(Object? path) {
  if (path is! String || path.contains('\\') || path.contains('\x00')) {
    return false;
  }
  final parts = path.split('/');
  return parts.length == 5 &&
      parts.first.isEmpty &&
      parts[1] == 'workspaces' &&
      parts[2].isNotEmpty &&
      parts[2] != '.' &&
      parts[2] != '..' &&
      parts[3] == 'artifacts' &&
      parts.last.length > '.html'.length &&
      parts.last.endsWith('.html');
}
