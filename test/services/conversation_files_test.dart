import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  const workspace = 'shared';
  const base = '/workspaces/$workspace';
  // Equal timestamps exercise the message ID tie-breaker on both stores.
  final time = DateTime(2026, 1, 1);

  for (final web in [false, true]) {
    group(web ? 'Web conversation files' : 'SQLite conversation files', () {
      late LocalChatHistory history;
      late int chat;
      late FileToolRootService root;

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          history = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final storage = DatabaseHelper(
              databaseName:
                  'conversation-files-${DateTime.now().microsecondsSinceEpoch}.db');
          final db = await storage.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          history = storage;
        }
        chat = await history
            .insertGroup(ChatGroup(title: 'A', workspaceId: workspace));
        final dir =
            await Directory.systemTemp.createTemp('conversation-files-');
        addTearDown(() => dir.delete(recursive: true));
        root = FileToolRootService(rootDirectory: dir);
      });

      Future<int> result(String tool, Map<String, dynamic> data,
              {int? owner,
              String? call,
              ToolExecutionStatus status = ToolExecutionStatus.success,
              MessageContentType type = MessageContentType.toolResult}) =>
          history.insertMessage(
              ChatMessage(
                text: tool,
                timestamp: time,
                status: MessageStatus.completed,
                role: MessageRole.assistant,
                contentType: type,
                payloadJson: ToolResult(
                  toolName: tool,
                  status: status,
                  data: data,
                  providerCallId: call,
                ).toJson(),
              ),
              owner ?? chat);

      Future<int> mutate(String tool, String path, {int? owner}) =>
          result(tool, {'filePath': path}, owner: owner);

      test('lists older outputs by conversation even in a shared directory',
          () async {
        final other = await history
            .insertGroup(ChatGroup(title: 'B', workspaceId: workspace));
        final remote = await history.insertGroup(ChatGroup(
            title: 'Remote', backendId: 'remote', workspaceId: workspace));
        final early = await mutate('Write', '$base/a/notes.md');
        await mutate('Write', '$base/b/other.md', owner: other);
        await mutate('Write', '$base/remote.md', owner: remote);
        for (var i = 0; i < 40; i++) {
          await history.insertMessage(
              ChatMessage(
                  text: 'Question $i', role: MessageRole.user, timestamp: time),
              chat);
        }
        final latest = await mutate('Write', '$base/latest.txt');
        expect((await history.historyPage(chat)).hasMore, isTrue);
        final files = await loadConversationFiles(history, chat);
        expect(files.map((f) => f.messageId), [latest, early]);
        expect(files.map((f) => f.name), ['latest.txt', 'notes.md']);
        expect((await loadConversationFiles(history, other)).single.name,
            'other.md');
        expect(await loadConversationFiles(history, remote), isEmpty);
        expect(await loadConversationFiles(history, -1), isEmpty);
        expect(
            await loadConversationFiles(history, chat, cancelled: () => true),
            isEmpty);
      });

      test(
          'ignores proposals, read-only tools, failed operations and unsafe paths',
          () async {
        const valid = '$base/kept.txt';
        final saved = await mutate('Write', valid);
        await result('Write', {'filePath': '$base/proposed'},
            type: MessageContentType.toolInvocation);
        await result('Delete', {'filePath': valid},
            status: ToolExecutionStatus.failure);
        await result('Write', {'filePath': '$base/failed'},
            status: ToolExecutionStatus.failure);
        await mutate('Read', '$base/read.txt');
        await mutate('share_result', '$base/shared.txt');
        for (final path in [
          '/memories/MEMORY.md',
          '/skills/guide.md',
          'workspaces/shared/doc.txt',
          '/workspaces//empty',
          '$base/',
          '$base/../another/escape',
          '$base/./bad',
          '$base/a\\b',
          '$base/x\x00y',
          'https://example.org/file',
        ]) {
          await mutate('Write', path);
        }
        final kept = (await loadConversationFiles(history, chat)).single;
        expect(kept.messageId, saved);
        expect(kept.agentPath, valid);
      });

      test('replays edits, recursive deletes and recreation in write order',
          () async {
        const path = '$base/draft/figure.svg';
        await result('create_visualization', {
          'artifactId': 'figure',
          'title': '图示.svg',
          'type': 'svg',
          'sourcePath': path,
        });
        final edit = await mutate('Edit', path);
        final edited = (await loadConversationFiles(history, chat)).single;
        expect(edited.name, '图示.svg');
        expect(edited.visual?.type, ArtifactType.svg);
        expect(edited.messageId, edit);
        await mutate('Write', '$base/draft/nested/notes.md');
        await mutate('Write', '$base/draft-2/kept.md');
        await mutate('Delete', '$base/draft');
        final rewrite = await mutate('Write', path);
        final files = await loadConversationFiles(history, chat);
        expect(files.map((f) => f.name), ['figure.svg', 'kept.md']);
        expect(files.first.messageId, rewrite);
        expect(files.first.visual, isNull);
        await mutate('Delete', path);
        expect((await loadConversationFiles(history, chat)).single.name,
            'kept.md');
      });

      test('edits retain application identity and deletion retires it',
          () async {
        const path = '$base/artifacts/notes.html';
        const instance = '0123456789abcdef0123456789abcdef';
        const creation = {
          'artifactId': 'notes',
          'title': '笔记',
          'type': 'html',
          'sourcePath': path,
          'instanceId': instance,
          'description': '记下想法',
          'uses': ['chat'],
        };
        await result('create_application', creation,
            status: ToolExecutionStatus.failure);
        await result('create_application', creation,
            type: MessageContentType.toolInvocation);
        await result('create_application', {...creation, 'instanceId': null});
        expect(await loadConversationFiles(history, chat), isEmpty);
        final created = await result('create_application', creation);
        await result('Edit', {
          'filePath': path,
          'instanceId': 'ab' * 16,
          'uses': ['photo'],
        });
        final file = root.resolveFile(path.substring(1));
        await file.parent.create(recursive: true);
        await file.writeAsString('<p>updated</p>');
        final edited = (await loadConversationFiles(history, chat)).single;
        expect(edited.visual, isNull);
        expect(edited.name, '笔记.html');
        final application = edited.application!;
        expect(application.instanceId, instance);
        expect(application.sourceMessageId, created);
        expect(application.groupId, chat);
        expect(application.uses, ['chat']);
        expect(application.sourcePath, path);
        expect(application.source, isNull);
        expect(utf8.decode(await edited.readBytes(root)), '<p>updated</p>');
        await mutate('Delete', '$base/artifacts');
        await result('Write', {...creation, 'filePath': path});
        final rewritten = (await loadConversationFiles(history, chat)).single;
        expect(rewritten.application, isNull);
        expect(rewritten.visual, isNull);
      });

      test('long history narrows the catalog and revalidates one source path',
          () async {
        const path = '$base/artifacts/notes.html';
        const instance = '0123456789abcdef0123456789abcdef';
        final other = await history
            .insertGroup(ChatGroup(title: 'B', workspaceId: workspace));
        final opening = await history.insertMessage(
            ChatMessage(
                role: MessageRole.user, text: 'Create', timestamp: time),
            chat);
        final creation = await result('create_application', {
          'artifactId': 'notes',
          'title': 'Notes',
          'type': 'html',
          'sourcePath': path,
          'instanceId': instance,
          'uses': ['chat'],
        });
        for (var i = 0; i < 120; i++) {
          await history.insertMessage(
              ChatMessage(
                  role: MessageRole.user, text: 'Question $i', timestamp: time),
              chat);
          await history.insertMessage(
              ChatMessage(
                  role: MessageRole.assistant,
                  text: 'Answer $i',
                  timestamp: time),
              chat);
          await mutate('Read', path);
          await mutate('Write', '$base/other-$i.md');
        }
        final latestUser = await history.insertMessage(
            ChatMessage(role: MessageRole.user, text: 'Edit', timestamp: time),
            chat);
        final edited = await mutate('Edit', path);
        await mutate('Delete', '$base/artifacts', owner: other);
        expect(await history.historyRows(groupId: chat).length, 484);
        const tools = {'create_application', 'Write', 'Edit', 'Delete'};
        expect(await history.historyToolResults(chat, toolNames: tools).length,
            122);
        final candidates = await history.historyToolResults(chat,
            toolNames: tools,
            payloadValues: {path, '$base/artifacts'}).toList();
        expect(candidates.map((row) => row['id']), [creation, edited]);

        final lifecycle = await loadApplicationLifecycle(history, chat);
        expect(lifecycle.entries[creation]?.turnId, '${chat}_$opening');
        expect(lifecycle.instances[instance]?.turnId, '${chat}_$latestUser');
        expect((await loadConversationFiles(history, chat)).length, 121);
        Future<ConversationFile?> open(int owner, String appId) =>
            loadConversationApplication(history,
                groupId: owner, sourcePath: path, instanceId: appId);
        expect((await open(chat, instance))?.messageId, edited);
        expect(await open(other, instance), isNull);
        expect(await open(chat, 'fedcba9876543210fedcba9876543210'), isNull);
        await mutate('Delete', '$base/artifacts');
        await mutate('Write', path);
        expect(await open(chat, instance), isNull);
      });

      test('conversation files retain the saved JSX source and runtime',
          () async {
        const path = '$base/artifacts/schedule.jsx';
        const creation = {
          'artifactId': 'schedule',
          'title': '日程',
          'type': 'html',
          'sourcePath': path,
          'instanceId': '0123456789abcdef0123456789abcdef',
          'uses': ['chat'],
        };
        await result('create_application', creation);
        await result('create_application', {...creation, 'runtime': 'react'});
        expect(await loadConversationFiles(history, chat), isEmpty);

        await result('create_application', {
          ...creation,
          'runtime': 'react-18.3.1',
        });
        await result('Edit', {'filePath': path});
        final source = (await loadConversationFiles(history, chat)).single;
        expect(source.name, '日程.jsx');
        expect(source.visual, isNull);
        expect(
            source.application?.applicationRuntime, ApplicationRuntime.react18);
      });

      test('editing a Three.js source retains the original runtime and data ID',
          () async {
        const path = '$base/artifacts/assembly.html';
        const instance = '0123456789abcdef0123456789abcdef';
        await result('create_application', {
          'artifactId': 'assembly',
          'title': '装配图',
          'type': 'html',
          'sourcePath': path,
          'instanceId': instance,
          'runtime': 'three-0.180.0',
          'uses': ['chat'],
        });
        await result('Edit', {
          'filePath': path,
          'instanceId': 'ab' * 16,
          'runtime': 'html',
          'uses': ['photo'],
        });

        final source = (await loadConversationFiles(history, chat)).single;
        expect(source.name, '装配图.html');
        expect(source.visual, isNull);
        expect(source.application?.applicationRuntime,
            ApplicationRuntime.three180);
        expect(source.application?.instanceId, instance);
        expect(source.application?.uses, ['chat']);
      });

      test('reopens the exact saved visual when titles and IDs are reused',
          () async {
        final artifacts = ArtifactFileStorageService(
          rootDirectory: root.rootDirectory,
          workspaceIdResolver: (_) async => workspace,
        );
        for (final version in ['first', 'second']) {
          final output = await artifacts.saveArtifactSource(
              groupId: chat,
              artifactId: 'chart',
              title: '趋势',
              type: ArtifactType.html,
              source: '<p>$version</p>');
          await result('create_visualization', output.toJson(), call: version);
        }
        final files = await loadConversationFiles(history, chat);
        expect(files, hasLength(2));
        expect(files.map((f) => f.name), everyElement('趋势.html'));
        expect(files.map((f) => f.visual?.callId), ['second', 'first']);
        expect(files.first.agentPath, isNot(files.last.agentPath));
        expect(utf8.decode(await files.first.readBytes(root)), '<p>second</p>');
        expect(utf8.decode(await files.last.readBytes(root)), '<p>first</p>');
        await expectLater(files.first.readBytes(null), throwsStateError);
      });

      test(
          'keeps document extracts, uploaded photos and generated images distinct',
          () async {
        final upload = await history.insertMessage(
            ChatMessage(text: '资料', role: MessageRole.user, timestamp: time),
            chat);
        final photo = ChatAttachment.image(
          localId: 'photo',
          fileName: 'photo.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready,
          localPath: '/workspaces/.default/attachments/persisted/photo.png',
        );
        await history.insertMessageAttachments(upload, [
          ChatAttachment(
            localId: 'doc',
            fileName: '文档.pdf',
            mimeType: 'application/pdf',
            status: ChatAttachmentStatus.ready,
            kind: ChatAttachmentKind.document,
            source: ChatAttachmentSource.localFile,
            providerFileRefJson: const {'text': '正文', 'truncated': true},
          ),
          photo,
          photo.copyWith(localId: 'bad', status: ChatAttachmentStatus.failed),
          photo.copyWith(
              localId: 'escape', localPath: '$base/../other/photo.png'),
        ]);
        final output = photo.copyWith(
            localId: 'output',
            fileName: '绘图.png',
            localPath: '$base/attachments/generated/output.png');
        final generation = await result('generate_image', {
          'generatedImages': [output.toJson()]
        });
        await history.insertMessageAttachments(generation, [output]);
        final failed = await result('generate_image', {},
            status: ToolExecutionStatus.failure);
        await history.insertMessageAttachments(
            failed, [output.copyWith(localId: 'failed')]);
        final files = await loadConversationFiles(history, chat);
        expect(files, hasLength(3));
        final image = files.first;
        expect(image.messageId, generation);
        expect(image.uploaded, isFalse);
        expect(image.isImage, isTrue);
        expect(image.attachment?.localId, 'output');
        final original = files.singleWhere((f) => f.uploaded && f.isImage);
        expect(original.name, 'photo.png');
        final document = files.singleWhere((f) => f.isExtract);
        expect(document.uploaded, isTrue);
        expect(document.attachment?.documentText, '正文');
        expect(document.attachment?.documentTruncated, isTrue);
      });

      test(
          'reopens edits at file tool precision and rejects a stale millisecond',
          () async {
        final file = root.resolveFile('workspaces/shared/note.txt');
        await file.parent.create(recursive: true);
        // Use a real write. Setting the modification time by hand can round
        // it to whole seconds and hide the difference on Apple platforms.
        await file.writeAsString('edit');
        final version =
            FileToolSessionGuard().snapshotForStat(await file.stat());
        Future<ConversationFile> edit(int stamp) async {
          await result('Edit', {
            'filePath': '$base/note.txt',
            'fileVersion': {...version.toJson(), 'modifiedAtMillis': stamp},
          });
          return (await loadConversationFiles(history, chat)).single;
        }

        final current = await edit(version.modifiedAtMillis);
        expect(utf8.decode(await current.readBytes(root)), 'edit');
        final stale = await edit(version.modifiedAtMillis + 1);
        await expectLater(
            stale.readBytes(root), throwsA(isA<FileSystemException>()));
      });

      test('only opens the recorded version of a shared output', () async {
        final other = await history
            .insertGroup(ChatGroup(title: 'B', workspaceId: workspace));
        final file = root.resolveFile('workspaces/shared/note.txt');
        await file.parent.create(recursive: true);
        Future<void> record(int owner, String text, DateTime modified) async {
          await file.writeAsString(text);
          await file.setLastModified(modified);
          final version =
              FileToolSessionGuard().snapshotForStat(await file.stat());
          await result(
              'Write',
              {
                'filePath': '$base/note.txt',
                'fileVersion': version.toJson(),
              },
              owner: owner);
        }

        await record(chat, 'first', time);
        final early = (await loadConversationFiles(history, chat)).single;
        expect(utf8.decode(await early.readBytes(root)), 'first');
        // Change each component of the version independently.
        await record(other, 'later', time.add(const Duration(days: 1)));
        await expectLater(
            early.readBytes(root), throwsA(isA<FileSystemException>()));
        await record(other, 'different length', time);
        await expectLater(
            early.readBytes(root), throwsA(isA<FileSystemException>()));
        final current = (await loadConversationFiles(history, other)).single;
        expect(utf8.decode(await current.readBytes(root)), 'different length');
      });

      test('refuses replaced files and parent directories on open', () async {
        await mutate('Write', '$base/doc/hello.txt');
        final entry = (await loadConversationFiles(history, chat)).single;
        final file = root.resolveFile('workspaces/shared/doc/hello.txt');
        await file.parent.create(recursive: true);
        await file.writeAsString('hello');
        expect(utf8.decode(await entry.readBytes(root)), 'hello');
        final private = root.resolveFile('memories/hello.txt');
        await private.parent.create();
        await private.writeAsString('private');
        await file.delete();
        final link = await Link(file.path).create(private.path);
        await expectLater(
            entry.readBytes(root), throwsA(isA<FileSystemException>()));
        await link.delete();
        await file.parent.delete();
        await Link(file.parent.path).create(private.parent.path);
        await expectLater(
            entry.readBytes(root), throwsA(isA<FileSystemException>()));
      }, skip: Platform.isWindows);
    });
  }
}
