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
  ApplicationStore(this._directory);

  factory ApplicationStore.forHost(FileToolRootService root) =>
      ApplicationStore(Directory(
          p.join(root.rootDirectory.parent.path, 'application-data')));

  final Directory _directory;
  static const maxBytes = 256 * 1024;
  static final _operations = SerialOperations();

  Directory _group(int groupId) =>
      Directory(p.join(_directory.path, groupId.toString()));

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
        if (bytes.length > maxBytes) {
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

  /// Deleting a conversation also removes application data for all its versions.
  Future<void> removeGroup(int groupId) => _operations.run(() async {
        final directory = _group(groupId);
        if (await directory.exists()) await directory.delete(recursive: true);
      });
}
