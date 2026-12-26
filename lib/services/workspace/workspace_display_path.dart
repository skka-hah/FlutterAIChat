import 'package:path/path.dart' as path;

/// Human-readable label for a file path. Never use it to locate a file or
/// authorize an operation. Relative paths, skills and memories keep their scope.
String workspaceDisplayPath(String rawPath) {
  final value = rawPath.trim().replaceAll('\\', '/');
  if (!value.startsWith('/workspaces/')) return rawPath;
  final normalized = path.posix.normalize(value);
  final parts = path.posix.split(normalized);
  if (parts.length < 3 || parts[1] != 'workspaces') return normalized;
  return parts.length == 3 ? '对话文件' : parts.skip(3).join('/');
}

/// Only these structured fields identify paths in a tool presentation.
const toolPathFields = {'file_path', 'filePath', 'path', 'sourcePath'};

/// Render references to declared tool targets in system labels. This is never
/// applied to file contents, user messages, assistant prose or search queries.
String displayToolPathReferences(String label, Map<String, dynamic> data) {
  var text = label;
  for (final key in toolPathFields) {
    final target = data[key];
    if (target is! String || target.isEmpty || !text.contains(target)) continue;
    text = text.replaceAll(target, workspaceDisplayPath(target));
  }
  return text;
}
