import 'dart:io';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/artifact/artifact_turn_projection.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

const first = '11111111111111111111111111111111';
const second = '22222222222222222222222222222222';
const third = '33333333333333333333333333333333';
const base = '/workspaces/shared/artifacts';

ChatMessage user(int id) => ChatMessage(
      id: id,
      role: MessageRole.user,
      text: 'request',
      timestamp: DateTime.fromMillisecondsSinceEpoch(id),
    );

ChatMessage result(int id, String name, Map<String, dynamic> data,
        {String status = 'success'}) =>
    ChatMessage(
      id: id,
      role: MessageRole.assistant,
      text: '',
      timestamp: DateTime.fromMillisecondsSinceEpoch(id),
      contentType: MessageContentType.toolResult,
      payloadJson: {'toolName': name, 'status': status, 'data': data},
    );

ChatMessage create(int id, String instance, String name, {String? replaces}) =>
    result(id, 'create_application', {
      'artifactId': 'notes',
      'title': '笔记',
      'type': 'html',
      'instanceId': instance,
      'sourcePath': '$base/$name.html',
      'uses': ['chat'],
      if (replaces != null) 'replacesInstanceId': replaces,
    });

void main() {
  test('only saved results that can affect applications refresh the history',
      () {
    expect(ApplicationLifecycle.affectsApplications(create(1, first, 'first')),
        isTrue);
    expect(
        ApplicationLifecycle.affectsApplications(result(2, 'Edit', {
          'filePath': '$base/first.html',
        })),
        isTrue);
    expect(
        ApplicationLifecycle.affectsApplications(result(3, 'Delete', {
          'filePath': base,
        })),
        isTrue);
    expect(
        ApplicationLifecycle.affectsApplications(result(4, 'web_search', {})),
        isFalse);
    expect(
        ApplicationLifecycle.affectsApplications(result(5, 'Write', {
          'filePath': '$base/notes.md',
        })),
        isFalse);
    expect(
        ApplicationLifecycle.affectsApplications(result(
            6,
            'Delete',
            {
              'filePath': base,
            },
            status: 'failure')),
        isFalse);
    expect(
        ApplicationLifecycle.affectsApplications(result(7, 'Delete', {
          'filePath': '/workspaces/shared/notes.txt',
        })),
        isFalse);
  });

  test('edits coalesce per turn and keep the original instance', () {
    final messages = [
      user(1),
      create(2, first, 'first'),
      user(3),
      result(4, 'Edit', {'filePath': '$base/first.html'}),
      result(5, 'Write', {'filePath': '$base/first.html'}),
      result(6, 'Edit', {'filePath': '$base/first.html'}, status: 'failure'),
    ];
    final lifecycle = ApplicationLifecycle.resolve(messages, 7);
    expect(lifecycle.entries.keys, unorderedEquals([2, 5]));
    expect(
        lifecycle.entries[2]!.applicationState, ApplicationEntryState.earlier);
    final update = lifecycle.entries[5]!;
    expect(update.instanceId, first);
    expect(update.isApplicationUpdate, isTrue);
    expect(update.turnId, '7_3');
    expect(update.applicationState, ApplicationEntryState.current);
    expect(lifecycle.currentAtPath('$base/first.html')!.instanceId, first);
  });

  test('only explicit replacement retires an instance and follows the chain',
      () {
    final messages = [
      user(1),
      create(2, first, 'first'),
      user(3),
      create(4, second, 'second'),
      user(5),
      create(6, third, 'third', replaces: first),
    ];
    final lifecycle = ApplicationLifecycle.resolve(messages, 7);
    expect(
        lifecycle.entries[2]!.applicationState, ApplicationEntryState.replaced);
    expect(lifecycle.entries[2]!.replacement!.instanceId, third);
    expect(
        lifecycle.entries[4]!.applicationState, ApplicationEntryState.current);
    expect(lifecycle.currentAtPath('$base/first.html'), isNull);
    expect(lifecycle.currentAtPath('$base/second.html')!.instanceId, second);
    final deleted = ApplicationLifecycle.resolve([
      ...messages,
      user(7),
      result(8, 'Delete', {'filePath': '$base/third.html'}),
    ], 7);
    expect(deleted.entries[6]!.applicationState,
        ApplicationEntryState.unavailable);
    expect(deleted.entries[2]!.replacement, isNull);
  });

  test('full catalog resolves an edit when creation is outside the page', () {
    final messages = [
      user(1),
      create(2, first, 'first'),
      user(3),
      result(4, 'Edit', {'filePath': '$base/first.html'}),
    ];
    final lifecycle = ApplicationLifecycle.resolve(messages, 7);
    final resolver = ArtifactTurnResolver(
      fileStorageService:
          ArtifactFileStorageService(rootDirectory: Directory.systemTemp),
    );
    final page = resolver.resolve(
      messages: messages.sublist(2),
      groupId: 7,
      applicationLifecycle: lifecycle,
    );
    expect(page.single.instanceId, first);
    expect(page.single.sourceMessageId, 4);
    final old = resolver.resolve(
      messages: messages.sublist(0, 2),
      groupId: 7,
      applicationLifecycle: lifecycle,
    );
    expect(old.single.applicationState, ApplicationEntryState.earlier);
  });

  test('React edits keep the saved runtime when replayed from history', () {
    const path = '$base/first.jsx';
    final edit = result(4, 'Edit', {'filePath': path, 'runtime': 'html'});
    final messages = [
      user(1),
      result(2, 'create_application', {
        'artifactId': 'notes',
        'title': '笔记',
        'type': 'html',
        'instanceId': first,
        'sourcePath': path,
        'runtime': 'react-18.3.1',
      }),
      user(3),
      edit,
    ];

    expect(ApplicationLifecycle.affectsApplications(edit), isTrue);
    final lifecycle = ApplicationLifecycle.resolve(messages, 7);
    final current = lifecycle.currentAtPath(path)!;
    expect(current.instanceId, first);
    expect(current.sourceMessageId, 4);
    expect(current.isApplicationUpdate, isTrue);
    expect(current.applicationRuntime, ApplicationRuntime.react18);
    expect(
        lifecycle.entries[2]?.applicationState, ApplicationEntryState.earlier);
    expect(
        lifecycle.entries[4]?.applicationRuntime, ApplicationRuntime.react18);
  });

  test(
      'deleting a directory retires entries and rewriting does not revive them',
      () {
    final lifecycle = ApplicationLifecycle.resolve([
      user(1),
      create(2, first, 'first'),
      user(3),
      result(4, 'Delete', {'filePath': base}),
      result(5, 'Write', {'filePath': '$base/first.html'}),
    ], 7);
    expect(lifecycle.entries[2]!.applicationState,
        ApplicationEntryState.unavailable);
    expect(lifecycle.entries, hasLength(1));
    expect(lifecycle.currentAtPath('$base/first.html'), isNull);
  });
}
