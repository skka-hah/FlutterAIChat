import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../utils/serial_operations.dart';
import '../file_tools/file_tool_root_service.dart';
import 'capabilities.dart';

/// Private state is a sibling of the agent sandbox. A key is always a JSON
/// property, never a filename. Writes, deletes and reads share one queue.
class ApplicationStore {
  ApplicationStore(this._directory, {int maxBytes = defaultMaxBytes})
      : _maxBytes = maxBytes;

  factory ApplicationStore.forHost(
    FileToolRootService root, {
    int maxBytes = defaultMaxBytes,
  }) =>
      ApplicationStore.forSandbox(root.rootDirectory, maxBytes: maxBytes);

  /// The compiler cache and app data live outside the agent's file root.
  factory ApplicationStore.forSandbox(
    Directory root, {
    int maxBytes = defaultMaxBytes,
  }) =>
      ApplicationStore(
        Directory(p.join(root.parent.path, 'application-data')),
        maxBytes: maxBytes,
      );

  final Directory _directory;
  final int _maxBytes;
  static const defaultMaxBytes = 4 * 1024 * 1024;
  static const maxBytes = defaultMaxBytes;
  static final _operations = SerialOperations();

  Directory _group(int groupId) =>
      Directory(p.join(_directory.path, groupId.toString()));

  File _builds(int groupId, String instanceId) {
    if (!ApplicationCapabilities.isValidInstanceId(instanceId)) {
      throw ArgumentError('Invalid application instance');
    }
    return File(p.join(_group(groupId).path, '$instanceId.builds.json'));
  }

  /// Look up only the compilation of the exact saved JSX and runtime version.
  Future<String?> readBuild(
          int groupId, String instanceId, String runtime, String source) =>
      _operations.run(() async {
        final builds = await _readBuilds(_builds(groupId, instanceId));
        for (final build in builds) {
          if (build['runtime'] == runtime && build['source'] == source) {
            return build['script'] as String;
          }
        }
        return null;
      });

  /// Keep the previous source's build until the editable file has been replaced.
  Future<void> saveBuild(int groupId, String instanceId, String runtime,
          String source, String script,
          {String? previousSource, required bool Function() active}) =>
      _operations.run(() async {
        final file = _builds(groupId, instanceId);
        final previous = await _readBuilds(file);
        final revisions = [
          {'runtime': runtime, 'source': source, 'script': script},
          if (previousSource != null && previousSource != source)
            ...previous
                .where((build) =>
                    build['runtime'] == runtime &&
                    build['source'] == previousSource)
                .take(1),
        ];
        if (!active()) throw PlatformException(code: 'unavailable');
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        try {
          await temp.writeAsString(jsonEncode(revisions), flush: true);
          if (!active()) throw PlatformException(code: 'unavailable');
          await temp.rename(file.path);
        } finally {
          if (await temp.exists()) await temp.delete();
        }
      });

  Future<List<Map<String, dynamic>>> _readBuilds(File file) async =>
      await file.exists()
          ? (jsonDecode(await file.readAsString()) as List)
              .cast<Map<String, dynamic>>()
          : const [];

  /// Called with host identities only. Never accept these fields from a page.
  Future<Object?> invoke(int groupId, String instanceId, String method,
          Map<String, dynamic> args,
          {required bool Function() active}) =>
      _operations.run(() async {
        final key = args['key'];
        if (!ApplicationCapabilities.isValidInstanceId(instanceId) ||
            key is! String ||
            key.isEmpty ||
            key.length > 128) {
          throw PlatformException(code: 'invalid_argument');
        }
        if (!active()) throw PlatformException(code: 'unavailable');
        final file = File(p.join(_group(groupId).path, '$instanceId.json'));
        final state = await file.exists()
            ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
            : <String, dynamic>{};
        switch (method) {
          case 'storage.get':
            return state[key];
          case 'storage.set':
            state[key] = args['value'];
          case 'storage.remove':
            if (!state.containsKey(key)) return null;
            state.remove(key);
          default:
            throw PlatformException(code: 'unavailable');
        }
        final bytes = utf8.encode(jsonEncode(state));
        if (bytes.length > _maxBytes) {
          throw PlatformException(code: 'quota_exceeded');
        }
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        try {
          await temp.writeAsBytes(bytes, flush: true);
          if (!active()) throw PlatformException(code: 'unavailable');
          await temp.rename(file.path);
        } finally {
          if (await temp.exists()) await temp.delete();
        }
        return null;
      });

  /// Host-only reset of one instance's saved values. Serialized with writes,
  /// independent of application source, compilation cache and other versions.
  Future<void> clearValues(int groupId, String instanceId,
          {required bool Function() active}) =>
      _operations.run(() async {
        if (groupId <= 0 ||
            !ApplicationCapabilities.isValidInstanceId(instanceId)) {
          throw ArgumentError('Invalid application owner');
        }
        final directory = _group(groupId);
        final file = File(p.join(directory.path, '$instanceId.json'));
        if (!active()) throw PlatformException(code: 'unavailable');
        if (await FileSystemEntity.isLink(_directory.path) ||
            await FileSystemEntity.isLink(directory.path) ||
            await FileSystemEntity.isLink(file.path)) {
          throw PlatformException(code: 'unavailable');
        }
        if (!await file.exists()) return;
        if (!active()) throw PlatformException(code: 'unavailable');
        await file.delete();
      });

  /// Deleting a conversation also removes application data for all its versions.
  Future<void> removeGroup(int groupId) => _operations.run(() async {
        final directory = _group(groupId);
        if (await directory.exists()) await directory.delete(recursive: true);
      });
}
