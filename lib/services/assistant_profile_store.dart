import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/serial_operations.dart';
import 'agent_run_manager.dart';

/// Assistant personality text and the revision required to replace it.
class AssistantProfile {
  const AssistantProfile({required this.text, required this.revision});

  /// Markdown instructions as saved, including leading and trailing whitespace.
  final String text;

  /// Opaque identity of the exact profile snapshot.
  final String revision;
}

/// The profile changed after the caller read or reviewed it.
class AssistantProfileConflict implements Exception {
  const AssistantProfileConflict();

  @override
  String toString() => 'The assistant profile has changed.';
}

/// The original caller lost permission before the profile could be saved.
class AssistantProfileOwnerUnavailable implements Exception {
  const AssistantProfileOwnerUnavailable();

  @override
  String toString() => 'The assistant profile update is no longer authorized.';
}

/// Reads and replaces the single installation-wide assistant personality store.
class AssistantProfileStore {
  AssistantProfileStore({Future<Directory> Function()? rootDirectoryProvider})
      : _supportDirectory =
            rootDirectoryProvider ?? getApplicationSupportDirectory,
        _preferences = null;

  /// Stores the assistant personality in [SharedPreferences] on Web hosts.
  AssistantProfileStore.preferences(SharedPreferences preferences)
      : _supportDirectory = null,
        _preferences = preferences;

  /// Maximum supported text length in Dart string code units.
  static const maxTextLength = 4000;

  /// Filename within the private assistant directory on native hosts.
  static const fileName = 'PERSONALITY.md';

  /// Preferences key used on Web hosts.
  static const preferencesKey = 'assistant.profile.v1';

  static const _defaultProfile = AssistantProfile(
    text: '用自然、简洁的语言交流。先回答重点，必要时再补充细节。',
    revision: 'default',
  );

  // This is a single installation-wide resource, even if more than one
  // caller constructs a store for it.
  static final _operations = SerialOperations();

  final Future<Directory> Function()? _supportDirectory;
  final SharedPreferences? _preferences;
  final _planningRevisions = Expando<String>();

  /// Returns the stored text or the built-in personality before the first save.
  Future<AssistantProfile> read() => _operations.run(() async {
        final preferences = _preferences;
        if (preferences != null) {
          return _readPreferencesSnapshot(preferences).profile;
        }
        final directory = await _assistantDirectory();
        return (await _readSnapshot(directory)).profile;
      });

  /// Reads the profile and binds its exact revision to the planning attempt.
  Future<AssistantProfile> readForPlanning(AgentRun owner) async {
    _planningRevisions[owner] = null;
    final snapshot = await read();
    _planningRevisions[owner] = snapshot.revision;
    return snapshot;
  }

  /// Returns the revision of the profile supplied to this planning attempt.
  String? planningRevisionFor(AgentRun owner) => _planningRevisions[owner];

  /// Saves the document only if its base revision and owner are current.
  Future<AssistantProfile> save(
    String text, {
    required String expectedRevision,
    bool Function()? canWrite,
  }) =>
      _operations.run(() async {
        if (text.length > maxTextLength) {
          throw ArgumentError(
              'Assistant profile exceeds $maxTextLength characters');
        }
        final bytes = utf8.encode(text);
        if (_decode(bytes) != text) {
          throw ArgumentError('Assistant profile must be valid UTF-8 text');
        }
        _checkOwner(canWrite);
        final preferences = _preferences;
        if (preferences != null) {
          return _savePreferences(
            preferences,
            text: text,
            bytes: bytes,
            expectedRevision: expectedRevision,
            canWrite: canWrite,
          );
        }
        final directory = await _assistantDirectory();
        final current = await _readSnapshot(directory);
        if (current.profile.revision != expectedRevision) {
          throw const AssistantProfileConflict();
        }

        await directory.create(recursive: true);
        final staging = await directory.createTemp('.personality-');
        try {
          final stagedFile = File(path.join(staging.path, fileName));
          await stagedFile.writeAsBytes(bytes, flush: true);
          // Bump the revision even for a same-text save or a change back to
          // earlier text. The timestamp travels with the file during rename.
          final modifiedAt = math.max(
            DateTime.now().millisecondsSinceEpoch,
            (current.modifiedAt ?? 0) + 1000,
          );
          await stagedFile.setLastModified(
            DateTime.fromMillisecondsSinceEpoch(modifiedAt, isUtc: true),
          );
          final stagedTimestamp =
              (await stagedFile.lastModified()).millisecondsSinceEpoch;
          final latest = await _readSnapshot(directory);
          if (latest.profile.revision != expectedRevision) {
            throw const AssistantProfileConflict();
          }
          _checkOwner(canWrite);
          stagedFile.renameSync(path.join(directory.path, fileName));
          return AssistantProfile(
            text: text,
            revision: _revision(bytes, stagedTimestamp),
          );
        } finally {
          try {
            await staging.delete(recursive: true);
          } on FileSystemException {
            // Cleanup cannot turn an already committed save into a failure.
          }
        }
      });

  Future<AssistantProfile> _savePreferences(
    SharedPreferences preferences, {
    required String text,
    required List<int> bytes,
    required String expectedRevision,
    required bool Function()? canWrite,
  }) async {
    final current = _readPreferencesSnapshot(preferences);
    if (current.profile.revision != expectedRevision) {
      throw const AssistantProfileConflict();
    }
    final modifiedAt = math.max(
      DateTime.now().millisecondsSinceEpoch,
      (current.modifiedAt ?? 0) + 1000,
    );
    final payload = jsonEncode({'text': text, 'modifiedAt': modifiedAt});
    final latest = _readPreferencesSnapshot(preferences);
    if (latest.profile.revision != expectedRevision) {
      throw const AssistantProfileConflict();
    }
    _checkOwner(canWrite);
    try {
      if (!await preferences.setString(preferencesKey, payload)) {
        await preferences.reload();
        throw StateError('Unable to persist assistant profile');
      }
    } catch (_) {
      await preferences.reload();
      rethrow;
    }
    return AssistantProfile(
      text: text,
      revision: _revision(bytes, modifiedAt),
    );
  }

  ({AssistantProfile profile, int? modifiedAt}) _readPreferencesSnapshot(
    SharedPreferences preferences,
  ) {
    const missing = (profile: _defaultProfile, modifiedAt: null);
    final raw = preferences.getString(preferencesKey);
    if (raw == null || raw.isEmpty) return missing;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Invalid assistant profile record');
    }
    final text = decoded['text'];
    final modifiedAt = decoded['modifiedAt'];
    if (text is! String || modifiedAt is! int) {
      throw const FormatException('Invalid assistant profile record');
    }
    if (text.length > maxTextLength) {
      throw const FormatException('Saved assistant profile is too long');
    }
    final bytes = utf8.encode(text);
    if (_decode(bytes) != text) {
      throw const FormatException('Saved assistant profile is invalid UTF-8');
    }
    return (
      profile: AssistantProfile(
        text: text,
        revision: _revision(bytes, modifiedAt),
      ),
      modifiedAt: modifiedAt,
    );
  }

  Future<Directory> _assistantDirectory() async =>
      Directory(path.join((await _supportDirectory!()).path, 'assistant'));

  Future<({AssistantProfile profile, int? modifiedAt})> _readSnapshot(
    Directory directory,
  ) async {
    const missing = (profile: _defaultProfile, modifiedAt: null);
    final directoryType =
        await FileSystemEntity.type(directory.path, followLinks: false);
    if (directoryType == FileSystemEntityType.notFound) return missing;
    if (directoryType != FileSystemEntityType.directory) {
      throw const FileSystemException('Invalid assistant profile directory');
    }
    final file = File(path.join(directory.path, fileName));
    final fileType = await FileSystemEntity.type(file.path, followLinks: false);
    if (fileType == FileSystemEntityType.notFound) return missing;
    if (fileType != FileSystemEntityType.file) {
      throw const FileSystemException('Invalid assistant profile file');
    }
    final before = await file.stat();
    if (before.size > maxTextLength * 4) {
      throw const FormatException('Saved assistant profile is too long');
    }
    final bytes = await file.readAsBytes();
    final after = await file.stat();
    if (before.modified != after.modified || before.size != bytes.length) {
      throw const AssistantProfileConflict();
    }
    final text = _decode(bytes);
    if (text.length > maxTextLength) {
      throw const FormatException('Saved assistant profile is too long');
    }
    final modifiedAt = after.modified.millisecondsSinceEpoch;
    return (
      profile:
          AssistantProfile(text: text, revision: _revision(bytes, modifiedAt)),
      modifiedAt: modifiedAt,
    );
  }

  static String _decode(List<int> bytes) {
    final text = utf8.decode(bytes);
    // The decoder strips an initial BOM. Keep an explicitly entered one.
    return bytes.length >= 3 &&
            bytes[0] == 0xef &&
            bytes[1] == 0xbb &&
            bytes[2] == 0xbf
        ? '\ufeff$text'
        : text;
  }

  static String _revision(List<int> bytes, int modifiedAt) =>
      '$modifiedAt:${sha256.convert(bytes)}';

  static void _checkOwner(bool Function()? canWrite) {
    if (canWrite?.call() == false) {
      throw const AssistantProfileOwnerUnavailable();
    }
  }
}
