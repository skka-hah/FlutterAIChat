import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat/chat_attachment.dart';
import '../models/chat/send_message_request.dart';
import '../services/follow_up_dispatch_queue.dart';
import '../services/session_runtime_config_service.dart';
import '../utils/logger.dart';

/// Best-effort UI checkpoints only. No checkpoint is an executable request,
/// an authoritative transcript entry or a source for automatic retries.
class ChatRecoveryRepository {
  ChatRecoveryRepository(this._preferences);

  final SharedPreferences? _preferences;

  /// Read a session-local checkpoint. Ignore invalid records independently.
  Map<String, dynamic>? read(int groupId, String name) {
    try {
      final data = _preferences?.getString(_key(groupId, name));
      if (data != null) return jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      Logger.w('ChatRecovery', 'Ignored malformed $name checkpoint');
    }
    return null;
  }

  /// Save only changed content. The preferences cache updates synchronously.
  void write(int groupId, String name, Map<String, dynamic>? value) {
    final preferences = _preferences;
    if (preferences == null) return;
    final key = _key(groupId, name);
    try {
      final encoded = value == null ? null : jsonEncode(value);
      if (preferences.get(key) == encoded) return;
      final operation = encoded == null
          ? preferences.remove(key)
          : preferences.setString(key, encoded);
      unawaited(operation.then<void>((ok) {
        if (!ok) Logger.w('ChatRecovery', 'Could not save $name checkpoint');
      }, onError: (Object error) {
        Logger.w('ChatRecovery', 'Could not save $name checkpoint');
      }));
    } catch (_) {
      Logger.w('ChatRecovery', 'Could not encode $name checkpoint');
    }
  }

  String _key(int id, String name) => 'chat.recovery.$id.$name';

  /// Protect all saved drafts and queues, including an unassigned chat.
  /// Propagate unreadable state so cleanup never treats it as an empty draft.
  ({Set<String> paths, List<String> text}) attachmentReferences() {
    final preferences = _preferences!;
    final paths = <String>{};
    final text = <String>[];
    void addPhotos(Map<String, dynamic> snapshot) {
      if (snapshot['text'] case final String value) text.add(value);
      final photos = snapshot['photos'] as List?;
      if (photos == null) return;
      for (final item in photos.cast<Map<String, dynamic>>()) {
        for (final key in ['localPath', 'thumbnailPath']) {
          final path = item[key] as String?;
          if (path != null) paths.add(path);
        }
      }
    }

    for (final key in preferences.getKeys()) {
      if (!key.startsWith('chat.recovery.') ||
          !(key.endsWith('.draft') || key.endsWith('.followUps'))) {
        continue;
      }
      final data =
          jsonDecode(preferences.getString(key)!) as Map<String, dynamic>;
      if (key.endsWith('.draft')) {
        addPhotos(data);
      } else {
        for (final entry
            in (data['entries'] as List).cast<Map<String, dynamic>>()) {
          addPhotos(entry);
        }
      }
    }
    return (paths: paths, text: text);
  }

  /// Clear the per-session data when its conversation is deleted.
  void remove(int groupId) {
    for (final name in ['draft', 'reading', 'followUps', 'preview']) {
      write(groupId, name, null);
    }
  }

  /// A draft has no database ID yet. Keep overlapping first sends separate.
  FollowUpDispatchQueue draftFollowUps(DateTime owner) => _queue(
        null,
        SessionRuntimeConfigService.draftGroupId,
        '${owner.microsecondsSinceEpoch}.followUps',
      );

  /// Only a local draft can display these receipts after a process restart.
  DateTime? get latestOpeningDraft {
    final prefix = _key(SessionRuntimeConfigService.draftGroupId, '');
    const suffix = '.followUps';
    int? latest;
    for (final key in _preferences?.getKeys() ?? const <String>{}) {
      if (!key.startsWith(prefix) || !key.endsWith(suffix)) continue;
      final name = key.substring(prefix.length);
      if (name.length <= suffix.length) continue;
      final micros =
          int.tryParse(name.substring(0, name.length - suffix.length));
      if (micros == null ||
          micros < 0 ||
          micros > 8640000000000000 ||
          (latest != null && micros <= latest)) {
        continue;
      }
      final entries =
          read(SessionRuntimeConfigService.draftGroupId, name)?['entries'];
      if (entries is List && entries.isNotEmpty) latest = micros;
    }
    return latest == null ? null : DateTime.fromMicrosecondsSinceEpoch(latest);
  }

  /// Restore unsent input into a non-dispatchable state. A crash between a
  /// database append and acknowledgement must never replay tools or input.
  FollowUpDispatchQueue followUps(int id) => _queue(id, id, 'followUps');

  FollowUpDispatchQueue _queue(int? id, int storageId, String name) {
    final queue = FollowUpDispatchQueue();
    final saved = read(storageId, name)?['entries'];
    if (saved is List) {
      for (final item in saved.whereType<Map<String, dynamic>>()) {
        final text = item['text'];
        final attachments = readPhotos(item);
        if (text is! String || (text.isEmpty && attachments.isEmpty)) continue;
        queue.recover(
          id,
          SendMessageRequest(text: text, attachments: attachments),
          isPrimary: item['primary'] == true,
        );
      }
    }
    queue.addListener(() {
      final entries = [
        for (final entry in queue.entriesForGroup(id))
          if (entry.stage != FollowUpStage.included &&
              entry.stage != FollowUpStage.sent)
            {
              'text': entry.request.text,
              'photos': photos(entry.request.attachments),
              if (entry.isPrimary) 'primary': true,
            },
      ];
      write(storageId, name, entries.isEmpty ? null : {'entries': entries});
    });
    return queue;
  }

  /// Keep durable file references only. Never store temporary picker paths,
  /// inline image data, provider tokens or transient upload metadata.
  static List<Map<String, dynamic>> photos(List<ChatAttachment> items) => [
        for (final item in items)
          if (item.kind == ChatAttachmentKind.document)
            {
              ...item.toJson(),
              'localPath': null,
              'thumbnailPath': null,
              'providerFileRefJson': {
                'text': item.documentText,
                'truncated': item.documentTruncated,
              },
            }
          else if (item.localPath?.startsWith('/workspaces/') == true)
            item.toJson()..remove('providerFileRefJson'),
      ];

  /// An interrupted upload cannot be resumed as a ready attachment.
  static List<ChatAttachment> readPhotos(Map<String, dynamic> snapshot) {
    final photos = <ChatAttachment>[];
    final stored = snapshot['photos'];
    if (stored is! List) return photos;
    for (final raw in stored) {
      try {
        final item = ChatAttachment.fromJson(raw as Map<String, dynamic>);
        photos.add(item.status == ChatAttachmentStatus.ready
            ? item
            : item.copyWith(status: ChatAttachmentStatus.failed));
      } catch (_) {
        Logger.w('ChatRecovery', 'Dropped malformed attachment reference');
      }
    }
    return photos;
  }
}
