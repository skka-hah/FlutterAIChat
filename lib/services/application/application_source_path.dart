import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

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

/// Companion module directory for a managed multi-file React application entry.
/// Example: `/workspaces/ws/artifacts/game.abc.app.jsx`
///       -> `/workspaces/ws/artifacts/game.abc.app.modules`
String? applicationModulesDirPath(String entrySourcePath) {
  if (!isManagedReactEntryPath(entrySourcePath)) return null;
  return '${entrySourcePath.substring(0, entrySourcePath.length - 4)}.modules';
}

/// True for a host-issued React/React-Three entry `.app.jsx` file.
bool isManagedReactEntryPath(Object? path) =>
    path is String &&
    (isApplicationSourcePath(path, runtime: ApplicationRuntime.react18) ||
        isApplicationSourcePath(path,
            runtime: ApplicationRuntime.reactThree180)) &&
    _managedReactName.hasMatch(path.split('/').last);

/// If [path] is a companion module under `<entry>.modules/<rel>`, returns its
/// owning entry `.app.jsx` path and normalized relative module key.
({String entryPath, String relativeModule})? parseManagedReactModulePath(
    Object? path) {
  if (path is! String || path.contains('\\') || path.contains('\x00')) {
    return null;
  }
  final parts = path.split('/');
  if (parts.length < 6 ||
      parts.first.isNotEmpty ||
      parts[1] != 'workspaces' ||
      parts[2].isEmpty ||
      parts[2] == '.' ||
      parts[2] == '..' ||
      parts[3] != 'artifacts') {
    return null;
  }
  final dir = parts[4];
  if (!dir.endsWith('.modules')) return null;
  final entryName = '${dir.substring(0, dir.length - '.modules'.length)}.jsx';
  if (!_managedReactName.hasMatch(entryName)) return null;
  final relParts = parts.sublist(5);
  final relative = normalizeApplicationModulePath(relParts.join('/'));
  if (relative == null) return null;
  return (
    entryPath: '/workspaces/${parts[2]}/artifacts/$entryName',
    relativeModule: relative,
  );
}

/// Host-issued JSX entry or companion module file belonging to an application.
bool isManagedReactApplicationSource(String path) =>
    isManagedReactEntryPath(path) || parseManagedReactModulePath(path) != null;

/// True for a managed companion `.app.modules` directory, any nested
/// subdirectory, or any file inside it. Used to prevent partial deletion from
/// invalidating the compiled build cache while the entry remains current.
bool isManagedReactModuleTarget(Object? path) {
  if (path is! String || path.contains('\\') || path.contains('\x00')) {
    return false;
  }
  final normalized = path.endsWith('/') && path.length > 1
      ? path.substring(0, path.length - 1)
      : path;
  final parts = normalized.split('/');
  if (parts.length < 5 ||
      parts.first.isNotEmpty ||
      parts[1] != 'workspaces' ||
      parts[2].isEmpty ||
      parts[2] == '.' ||
      parts[2] == '..' ||
      parts[3] != 'artifacts') {
    return false;
  }
  final dir = parts[4];
  if (!dir.endsWith('.modules')) return false;
  final entryName = '${dir.substring(0, dir.length - '.modules'.length)}.jsx';
  return _managedReactName.hasMatch(entryName);
}

/// Normalizes a relative companion module path (e.g. `./engine.js` -> `engine.js`).
/// Rejects path traversal, hidden segments, and unsupported extensions.
String? normalizeApplicationModulePath(String raw) {
  var value = raw.trim().replaceAll('\\', '/');
  while (value.startsWith('./')) {
    value = value.substring(2);
  }
  if (value.isEmpty || value.startsWith('/') || value.contains('\x00')) {
    return null;
  }
  final segments = value.split('/');
  if (segments.length > 4) return null;
  for (final seg in segments) {
    if (seg.isEmpty ||
        seg == '.' ||
        seg == '..' ||
        seg.startsWith('.') ||
        !_moduleSegment.hasMatch(seg)) {
      return null;
    }
  }
  final last = segments.last;
  if (!(last.endsWith('.js') ||
      last.endsWith('.jsx') ||
      last.endsWith('.json') ||
      last.endsWith('.css'))) {
    return null;
  }
  final normalized = segments.join('/');
  if (normalized.toLowerCase() == 'index.jsx') return null;
  return normalized;
}

/// Deterministic build cache key. For single-file apps without companion modules,
/// returns [entrySource] verbatim to remain compatible with existing build caches.
String applicationBuildSourceKey(
  String entrySource, [
  Map<String, String> files = const {},
]) {
  if (files.isEmpty) return entrySource;
  final sortedKeys = files.keys.toList()..sort();
  return jsonEncode({
    'entry': entrySource,
    'files': [
      for (final key in sortedKeys) [key, files[key]],
    ],
  });
}

/// Reads companion module files for a managed React application entry, if any.
Future<Map<String, String>> readApplicationCompanionFiles(
  Directory sandboxRoot,
  String entrySourcePath, {
  int maxTotalBytes = 384 * 1024,
  int maxFiles = 16,
}) async {
  final dirRelative = applicationModulesDirPath(entrySourcePath);
  if (dirRelative == null) return const {};
  final dir = Directory(p.join(sandboxRoot.path, dirRelative.substring(1)));
  if (await FileSystemEntity.isLink(dir.path) || !await dir.exists()) {
    return const {};
  }
  final result = <String, String>{};
  final seenLower = <String>{};
  var totalBytes = 0;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final rel = p.posix.normalize(
      p.relative(entity.path, from: dir.path).replaceAll('\\', '/'),
    );
    final normalized = normalizeApplicationModulePath(rel);
    if (normalized == null || !seenLower.add(normalized.toLowerCase())) {
      continue;
    }
    if (result.length >= maxFiles) {
      throw const FormatException('Companion module file count exceeds limit');
    }
    final length = await entity.length();
    if (length < 0 || totalBytes + length > maxTotalBytes) {
      throw const FormatException('Companion module files exceed size limit');
    }
    final bytes = await entity.readAsBytes();
    totalBytes += bytes.length;
    if (totalBytes > maxTotalBytes) {
      throw const FormatException('Companion module files exceed size limit');
    }
    result[normalized] = utf8.decode(bytes);
  }
  return result;
}

final _managedReactName =
    RegExp(r'^[a-z0-9-]{1,40}\.[A-Za-z0-9_-]{16}\.app(?:-\d+)?\.jsx$');
final _moduleSegment = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
