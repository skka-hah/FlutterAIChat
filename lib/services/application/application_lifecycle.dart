import '../../models/artifact/artifact_turn_projection.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../../storage/chat_storage.dart';
import '../../storage/local_chat_history.dart';
import 'application_creation_projection.dart';
import 'application_source_path.dart';

/// Replays successful conversation-owned application operations. File edits
/// retain the original instance; only an explicit creation can replace it.
class ApplicationLifecycle {
  ApplicationLifecycle._(this.entries, this.instances);

  /// Timeline entries keyed by the persisted result message.
  final Map<int, ArtifactTurnProjection> entries;

  /// The latest reference and state for each created instance.
  final Map<String, ArtifactTurnProjection> instances;

  static const mutationToolNames = {
    'create_application',
    'Delete',
    'Edit',
    'Write'
  };

  /// Whether this saved result can add or change an application entry.
  static bool affectsApplications(ChatMessage message) {
    final payload = message.payloadJson;
    if (!message.isAssistant ||
        message.contentType != MessageContentType.toolResult ||
        payload?['status'] != ToolExecutionStatus.success.name ||
        payload?['errorMessage'] == 'tool_not_executed') {
      return false;
    }
    final data = payload?['data'];
    return switch (payload?['toolName']) {
      'create_application' => true,
      'Delete' => data is Map && _canRemoveApplicationSource(data['filePath']),
      'Edit' ||
      'Write' =>
        data is Map &&
            (isApplicationSourcePath(data['filePath']) ||
                parseManagedReactModulePath(data['filePath']) != null),
      _ => false,
    };
  }

  static bool _canRemoveApplicationSource(Object? path) =>
      path is String &&
      (isApplicationSourcePath(path) ||
          path == '/workspaces' ||
          _applicationDirectory.hasMatch(path));

  static final _applicationDirectory =
      RegExp(r'^/workspaces/[^/]+(?:/artifacts)?$');

  /// Resolve a source only when it belongs to a current application.
  ArtifactTurnProjection? currentAtPath(String path) {
    for (final app in instances.values) {
      if (app.sourcePath == path &&
          app.applicationState == ApplicationEntryState.current) {
        return app;
      }
    }
    return null;
  }

  static ApplicationLifecycle resolve(
    List<ChatMessage> messages,
    int groupId, {
    Map<int, int> openingMessages = const {},
  }) {
    final sorted = [...messages]..sort(compareChatMessagesForTimeline);
    final originals = <String, ArtifactTurnProjection>{};
    final paths = <String, String>{};
    final replacements = <String, String>{};
    final removed = <String>{};
    final events = <String, Map<String, ChatMessage>>{};
    var turn = '';
    var userIndex = 0;
    for (final message in sorted) {
      if (message.isUser) {
        userIndex++;
        turn = '${groupId}_${message.id ?? 'user_$userIndex'}';
        continue;
      }
      if (openingMessages[message.id] case final opening?) {
        turn = '${groupId}_$opening';
      }
      if (turn.isEmpty) {
        turn = '${groupId}_${message.id ?? 'user_${userIndex + 1}'}';
      }
      if (!message.isAssistant ||
          message.contentType != MessageContentType.toolResult ||
          message.payloadJson == null ||
          message.id == null) {
        continue;
      }
      final result = ToolResult.fromJson(message.payloadJson!);
      if (result.status != ToolExecutionStatus.success || result.isSkipped) {
        continue;
      }
      if (result.toolName == 'create_application') {
        final app = ApplicationCreationProjection.savedApplication(
          message: message,
          result: result,
          groupId: groupId,
          turnId: turn,
        );
        if (app == null) continue;
        final id = app.instanceId!;
        if (originals.containsKey(id) || paths.containsKey(app.sourcePath)) {
          continue;
        }
        final prior = result.data['replacesInstanceId'];
        if (prior is String &&
            originals.containsKey(prior) &&
            !removed.contains(prior) &&
            !replacements.containsKey(prior)) {
          replacements[prior] = id;
        }
        originals[id] = app;
        paths[app.sourcePath] = id;
        events[id] = {turn: message};
      } else if (result.toolName == 'Edit' || result.toolName == 'Write') {
        final filePath = result.data['filePath'];
        final targetPath =
            parseManagedReactModulePath(filePath)?.entryPath ?? filePath;
        final id = paths[targetPath];
        if (id != null &&
            !removed.contains(id) &&
            !replacements.containsKey(id)) {
          // Several edits in one turn produce a single entry at the last edit.
          events[id]![turn] = message;
        }
      } else if (result.toolName == 'Delete') {
        final path = result.data['filePath'];
        if (path is! String || path.isEmpty) continue;
        for (final entry in paths.entries) {
          if (entry.key == path || entry.key.startsWith('$path/')) {
            removed.add(entry.value);
          }
        }
      }
    }

    final instances = <String, ArtifactTurnProjection>{};
    for (final entry in originals.entries) {
      final id = entry.key;
      final last = events[id]!.entries.last;
      final state = replacements.containsKey(id)
          ? ApplicationEntryState.replaced
          : removed.contains(id)
              ? ApplicationEntryState.unavailable
              : ApplicationEntryState.current;
      instances[id] = entry.value.withApplicationEntry(
        turnId: last.key,
        messageId: last.value.id,
        time: last.value.timestamp,
        isUpdate: last.value.id != entry.value.sourceMessageId,
        state: state,
      );
    }

    ArtifactTurnProjection? targetFor(String id) {
      final visited = <String>{};
      while (replacements.containsKey(id) && visited.add(id)) {
        id = replacements[id]!;
      }
      final target = instances[id];
      return target?.applicationState == ApplicationEntryState.current
          ? target
          : null;
    }

    final entries = <int, ArtifactTurnProjection>{};
    for (final entry in originals.entries) {
      final id = entry.key;
      final app = entry.value;
      final current = instances[id]!;
      final history = events[id]!.entries.toList();
      for (var index = 0; index < history.length; index++) {
        final event = history[index];
        final state = current.applicationState == ApplicationEntryState.current
            ? index == history.length - 1
                ? ApplicationEntryState.current
                : ApplicationEntryState.earlier
            : current.applicationState;
        final target =
            state == ApplicationEntryState.replaced ? targetFor(id) : null;
        entries[event.value.id!] = app.withApplicationEntry(
          turnId: event.key,
          messageId: event.value.id,
          time: event.value.timestamp,
          isUpdate: event.value.id != app.sourceMessageId,
          state: state,
          replacement: target,
        );
      }
    }
    return ApplicationLifecycle._(
        Map.unmodifiable(entries), Map.unmodifiable(instances));
  }
}

/// Read ownership from persisted results, including pages outside the viewport.
Future<ApplicationLifecycle> loadApplicationLifecycle(
  ChatStorage storage,
  int groupId, {
  bool Function()? cancelled,
}) async {
  if ((await storage.getGroupById(groupId))?.isLocal != true ||
      cancelled?.call() == true) {
    return ApplicationLifecycle.resolve(const [], groupId);
  }
  final messages = <ChatMessage>[];
  final openings = <int, int>{};
  if (storage is LocalChatHistory) {
    await for (final row in storage.historyToolResults(
      groupId,
      toolNames: ApplicationLifecycle.mutationToolNames,
      includeOpeningMessage: true,
    )) {
      if (cancelled?.call() == true) {
        return ApplicationLifecycle.resolve(const [], groupId);
      }
      final message = ChatMessage.fromMap(row);
      if (!ApplicationLifecycle.affectsApplications(message)) continue;
      if (row['opening_message_id'] case final int opening) {
        openings[message.id!] = opening;
      }
      messages.add(message);
    }
  } else {
    messages.addAll(await storage.getMessagesByGroup(groupId));
  }
  return ApplicationLifecycle.resolve(messages, groupId,
      openingMessages: openings);
}
