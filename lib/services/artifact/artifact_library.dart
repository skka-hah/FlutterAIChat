import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/artifact/artifact_turn_projection.dart';
import '../../models/chat_group.dart';
import '../../storage/local_chat_history.dart';
import '../../utils/logger.dart';
import '../conversation_files.dart';
import '../file_tools/file_tool_root_service.dart';
import 'artifact_source_sanitizer.dart';

/// A metadata-only reference. The same name may occur in several deliveries.
class LibraryEntry {
  LibraryEntry._(this.owner, this.file);

  /// Local conversation whose successful tool result owns this item.
  final ChatGroup owner;

  /// Last recorded change, without the source or attachment contents.
  final ConversationFile file;

  /// Use the creation message, not the model's reusable ID or a file path.
  String get key {
    final created =
        file.visual?.creationMessageId ?? file.application!.sourceMessageId!;
    return '${owner.id}.$created';
  }

  /// Display title without the extension added by the file browser.
  String get title => p.posix.withoutExtension(file.name);

  /// Search only the two labels presented in the catalog.
  bool matches(String query) {
    final text = '$title ${owner.title}'.toLowerCase();
    return query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(text.contains);
  }

  /// Load a visual after an explicit open. Apps always use ApplicationPage.
  Future<ArtifactTurnProjection> readVisual(FileToolRootService root) async {
    final visual = file.visual!;
    final bytes = await file.readBytes(root,
        maxBytes: ArtifactSourceSanitizer.defaultMaxBytes);
    return ArtifactTurnProjection(
      artifactId: visual.id,
      type: visual.type,
      title: title,
      source: utf8.decode(bytes),
      sourcePath: file.agentPath!,
      turnId: '${owner.id}_${file.messageId}',
      providerCallId: visual.callId,
      sourceMessageId: file.messageId,
      createdAt: file.updatedAt,
      updatedAt: file.updatedAt,
    );
  }
}

/// Rebuilds the cross-conversation catalog only when the user browses it.
class ArtifactLibrary {
  ArtifactLibrary(this._history, this._preferences);

  final LocalChatHistory _history;
  final SharedPreferences _preferences;
  static const _prefix = 'library.favorite.';

  static const _artifactCreationTools = {
    'create_visualization',
    'create_application',
  };

  /// Newest change first, including archived local conversations.
  Future<List<LibraryEntry>> list({bool Function()? cancelled}) async {
    final stale =
        _preferences.getKeys().where((k) => k.startsWith(_prefix)).toSet();
    final entries = <LibraryEntry>[];
    final candidateGroups = await _history.groupsWithToolResults(
      toolNames: _artifactCreationTools,
    );
    if (cancelled?.call() == true) return const [];
    for (final group in await _history.getAllGroups()) {
      if (cancelled?.call() == true) return const [];
      if (!group.isLocal ||
          group.id == null ||
          !candidateGroups.contains(group.id)) {
        continue;
      }
      final files = await loadConversationFiles(_history, group.id!,
          artifactsOnly: true, cancelled: cancelled);
      for (final file in files) {
        final entry = LibraryEntry._(group, file);
        entries.add(entry);
        stale.remove('$_prefix${entry.key}');
      }
    }
    // Only a complete scan can retire deleted or replaced bookmarks.
    if (cancelled?.call() == true) return const [];
    for (final key in stale) {
      try {
        await _preferences.remove(key);
      } catch (_) {
        // An orphaned preference cannot grant access or block browsing.
        Logger.w('ArtifactLibrary', 'library.favorite_cleanup_failed');
      }
    }
    return entries
      ..sort((a, b) {
        final time = b.file.updatedAt.compareTo(a.file.updatedAt);
        return time != 0 ? time : b.file.messageId.compareTo(a.file.messageId);
      });
  }

  /// Recheck the exact item after a menu, session change or catalog delay.
  Future<LibraryEntry?> resolve(LibraryEntry selected) async {
    final group = await _history.getGroupById(selected.owner.id!);
    if (group == null || !group.isLocal) return null;
    final files =
        await loadConversationFiles(_history, group.id!, artifactsOnly: true);
    for (final file in files) {
      final entry = LibraryEntry._(group, file);
      if (entry.key == selected.key &&
          file.messageId == selected.file.messageId &&
          file.agentPath == selected.file.agentPath &&
          file.application?.instanceId ==
              selected.file.application?.instanceId &&
          file.visual == selected.file.visual) {
        return entry;
      }
    }
    return null;
  }

  /// Favorites contain only numeric owner and creation identifiers.
  bool isFavorite(LibraryEntry item) =>
      _preferences.get('$_prefix${item.key}') == true;

  /// Each favorite is independent of other rows and of source edits.
  Future<bool> setFavorite(LibraryEntry item, bool favorite) async {
    final key = '$_prefix${item.key}';
    try {
      final saved = favorite
          ? await _preferences.setBool(key, true)
          : await _preferences.remove(key);
      if (saved) return true;
    } catch (_) {
      Logger.w('ArtifactLibrary', 'library.favorite_write_failed');
    }
    // SharedPreferences mutates its cache before the platform acknowledges.
    await _preferences.reload();
    return false;
  }
}
