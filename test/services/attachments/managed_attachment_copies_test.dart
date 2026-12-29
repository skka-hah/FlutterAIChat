import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _originalBytes = [137, 80, 78, 71, 0, 255];
const _workspace = 'ws_20260602_a3k9qx';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late _AttachmentHostFixture host;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('managed-copies-');
    host = _AttachmentHostFixture(root);
    addTearDown(host.dispose);
    await host.open();
  });

  test('cold start reclaims unreferenced imported and generated copies',
      () async {
    final imported = await host.imported('imported');
    final generated = await host.generated('generated');
    final workspaceCopy = await host.imported('scoped', workspace: _workspace);

    expect(imported.localPath, contains('/.default/attachments/persisted/'));
    expect(generated.localPath, contains('/.default/attachments/generated/'));
    expect(workspaceCopy.localPath,
        contains('/$_workspace/attachments/persisted/'));
    for (final copy in [imported, generated, workspaceCopy]) {
      expect(await host.fileFor(copy).readAsBytes(), _originalBytes);
    }

    await host.open();

    for (final copy in [imported, generated, workspaceCopy]) {
      expect(await host.fileFor(copy).exists(), isFalse);
    }
    for (final id in ['imported', 'scoped']) {
      expect(await host.originalFor(id).readAsBytes(), _originalBytes);
    }
  });

  test('batches rotate past embedded references and keep quoted paths',
      () async {
    final owner = await host.group('Generated results');
    final protected = <File>[];
    for (var i = 0; i < 8; i++) {
      final copy =
          await host.generated(Platform.isWindows ? 'photo-$i' : 'photo"-$i');
      await host.reference(
          owner, copy, _StoredAttachmentReference.toolResultEvent);
      protected.add(host.fileFor(copy));
    }
    final orphan = host.fileFor(await host.generated('abandoned'));
    await host.open();
    expect(await orphan.exists(), isTrue);
    await host.open();
    expect(await orphan.exists(), isFalse);
    for (final file in protected) {
      expect(await file.readAsBytes(), _originalBytes);
    }
  });

  test('workspace-relative links in saved text and a draft keep their copies',
      () async {
    final owner = await host.group('Workspace notes');
    final saved = await host.imported('a b');
    final unsent = await host.generated('photo');
    final unused = await host.generated('unused');
    await host.store.insertMessage(
        ChatMessage(
          role: MessageRole.user,
          text: '[image](./attachments/persisted/a%20b_demo.png)',
          status: MessageStatus.completed,
        ),
        owner);
    final prefs = await SharedPreferences.getInstance();
    final key = 'chat.recovery.$owner.draft';
    await prefs.setString(
        key,
        jsonEncode({
          'text': '![photo](../attachments/generated/photo_generated.png)',
        }));
    await host.open();
    expect(await host.fileFor(saved).exists(), isTrue);
    expect(await host.fileFor(unsent).exists(), isTrue);
    expect(await host.fileFor(unused).exists(), isFalse);
    await prefs.remove(key);
    await host.store.deleteGroup(owner);
    await host.open();
    expect(await host.fileFor(saved).exists(), isFalse);
    expect(await host.fileFor(unsent).exists(), isFalse);
  });

  test('reused copies stay until the last message in any group is deleted',
      () async {
    final firstGroup = await host.group('First', workspace: _workspace);
    final otherGroup = await host.group('Other');
    final copy = await host.imported('reused', workspace: _workspace);
    final first = await host.pair(firstGroup, copy);
    await host.pair(firstGroup, copy);
    final last = await host.pair(otherGroup, copy);

    expect(await host.deletePair(firstGroup, first), isTrue);
    await host.open();
    expect(await host.fileFor(copy).readAsBytes(), _originalBytes);

    await host.store.deleteGroup(firstGroup);
    await host.open();
    expect(await host.fileFor(copy).readAsBytes(), _originalBytes);
    expect(
        (await host.store.getMessageAttachments(last.question))
            .single
            .localPath,
        copy.localPath);

    expect(await host.deletePair(otherGroup, last), isTrue);
    await host.open();
    expect(await host.fileFor(copy).exists(), isFalse);
    expect(await host.originalFor('reused').readAsBytes(), _originalBytes);
  });

  for (final reference in _StoredAttachmentReference.values) {
    test('keeps a copy owned only by ${reference.label}', () async {
      final owner = await host.group('Reference owner');
      final copy = switch (reference) {
        _StoredAttachmentReference.toolResultEvent ||
        _StoredAttachmentReference.toolResultMessage ||
        _StoredAttachmentReference.turnStep =>
          await host.generated('referenced'),
        _ => await host.imported('referenced'),
      };
      await host.reference(owner, copy, reference);

      await host.open();
      expect(await host.fileFor(copy).readAsBytes(), _originalBytes);

      await host.store.deleteGroup(owner);
      await host.open();
      expect(await host.fileFor(copy).exists(), isFalse);
    });
  }

  test('cold start keeps saved draft, new draft and queued attachments',
      () async {
    final group = await host.group('Recovery owner');
    final draft = await host.imported('draft');
    final newDraft = await host.imported('unsent');
    final followUp = await host.imported('queued');
    final prefs = await SharedPreferences.getInstance();
    const newGroup = SessionRuntimeConfigService.draftGroupId;
    final draftKey = 'chat.recovery.$group.draft';
    const newDraftKey = 'chat.recovery.$newGroup.draft';
    final queueKey = 'chat.recovery.$group.followUps';
    await prefs.setString(
        draftKey,
        jsonEncode({
          'text': 'draft text',
          'photos': ChatRecoveryRepository.photos([draft]),
        }));
    await prefs.setString(
        newDraftKey,
        jsonEncode({
          'text': 'new conversation text',
          'photos': ChatRecoveryRepository.photos([newDraft]),
        }));
    await prefs.setString(
        queueKey,
        jsonEncode({
          'entries': [
            {
              'text': 'queued text',
              'photos': ChatRecoveryRepository.photos([followUp]),
            },
          ],
        }));

    await host.open();
    expect(await host.fileFor(draft).readAsBytes(), _originalBytes);
    expect(await host.fileFor(newDraft).readAsBytes(), _originalBytes);
    expect(await host.fileFor(followUp).readAsBytes(), _originalBytes);

    await prefs.remove(draftKey);
    await host.open();
    expect(await host.fileFor(draft).exists(), isFalse);
    expect(await host.fileFor(newDraft).exists(), isTrue);
    expect(await host.fileFor(followUp).exists(), isTrue);

    await prefs.remove(newDraftKey);
    await prefs.remove(queueKey);
    await host.open();
    expect(await host.fileFor(newDraft).exists(), isFalse);
    expect(await host.fileFor(followUp).exists(), isFalse);
  });

  test('an unreadable recovery checkpoint postpones cleanup until repaired',
      () async {
    final group = await host.group('Recovered conversation');
    final draft = await host.imported('repairable-draft');
    final stray = await host.generated('unlinked');
    final prefs = await SharedPreferences.getInstance();
    final draftKey = 'chat.recovery.$group.draft';
    await prefs.setString(draftKey, '{"photos":[');

    await host.open();

    expect(await host.fileFor(draft).readAsBytes(), _originalBytes);
    expect(await host.fileFor(stray).readAsBytes(), _originalBytes);
    await prefs.setString(
        draftKey,
        jsonEncode({
          'text': 'repaired draft',
          'photos': ChatRecoveryRepository.photos([draft]),
        }));

    await host.open();

    expect(await host.fileFor(draft).readAsBytes(), _originalBytes);
    expect(await host.fileFor(stray).exists(), isFalse);
  });

  test('a failed conversation delete never releases its attachments', () async {
    final owner = await host.group('Delete fails');
    final copy = await host.imported('rollback');
    final pair = await host.pair(owner, copy);
    await (await host.store.database).execute('''
      CREATE TRIGGER reject_chat_deletion BEFORE DELETE ON chat_groups
      BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
    ''');

    await expectLater(
        host.store.deleteGroup(owner), throwsA(isA<DatabaseException>()));
    await host.open();
    expect(await host.store.getGroupById(owner), isNotNull);
    expect(await host.store.getMessageAttachments(pair.question), hasLength(1));
    expect(await host.fileFor(copy).readAsBytes(), _originalBytes);

    await (await host.store.database)
        .execute('DROP TRIGGER reject_chat_deletion');
    await host.store.deleteGroup(owner);
    await host.open();
    expect(await host.fileFor(copy).exists(), isFalse);
  });

  test('keeps an unregistered legacy file and a sibling user file', () async {
    final owner = await host.group('Old history');
    final copy = await host.imported('registered');
    final legacy = copy.copyWith(
      localId: 'legacy',
      fileName: 'same-name.png',
      localPath:
          '/workspaces/.default/attachments/persisted/legacy_same-name.png',
    );
    final legacyFile = host.fileFor(legacy);
    await legacyFile.writeAsBytes(_originalBytes);
    final sibling = File(p.join(legacyFile.parent.path, 'user-notes.txt'));
    await sibling.writeAsString('work in progress');
    await host.pair(owner, legacy);
    await host.store.deleteGroup(owner);

    await host.open();

    expect(await host.fileFor(copy).exists(), isFalse);
    expect(await legacyFile.readAsBytes(), _originalBytes);
    expect(await sibling.readAsString(), 'work in progress');
  });

  test('keeps a replacement with the same length and modification time',
      () async {
    final copy = await host.imported('replaced');
    final file = host.fileFor(copy);
    final original = await file.stat();
    final reference = File(p.join(host.root.path, 'original-timestamp'));
    await _copyTimestamp(file, reference);
    final replacement = _originalBytes.reversed.toList();
    await file.writeAsBytes(replacement, flush: true);
    await _copyTimestamp(reference, file);
    final changed = await file.stat();
    expect(changed.size, original.size);
    expect(changed.modified, original.modified);

    await host.open();

    expect(await file.readAsBytes(), replacement);
    expect(await host.originalFor('replaced').readAsBytes(), _originalBytes);
  },
      skip: Platform.isWindows
          ? 'Preserves subsecond times with POSIX touch'
          : false);

  test('does not follow a linked parent even for the original copy', () async {
    final copy = await host.imported('linked');
    final file = host.fileFor(copy);
    final parent = file.parent;
    final movedParent = await parent.rename(p.join(host.root.path, 'other'));
    final target = File(p.join(movedParent.path, p.basename(file.path)));
    final link = await Link(parent.path).create(movedParent.path);

    await host.open();

    expect(await link.exists(), isTrue);
    expect(await target.readAsBytes(), _originalBytes);
    expect(await host.originalFor('linked').readAsBytes(), _originalBytes);
  },
      skip: Platform.isWindows
          ? 'Directory links require extra host privileges'
          : false);
}

Future<void> _copyTimestamp(File source, File target) async {
  // Dart truncates setLastModified to whole seconds on macOS.
  final result = await Process.run('touch', ['-r', source.path, target.path]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

enum _StoredAttachmentReference {
  messageMetadata('message attachment metadata'),
  transcript('a user-input transcript event'),
  toolResultEvent('a generated-image result event'),
  toolResultMessage('a generated-image result message'),
  turnStep('a generated-image step result'),
  artifact('a saved artifact');

  const _StoredAttachmentReference(this.label);
  final String label;
}

typedef _Pair = ({int question, int answer});

class _AttachmentHostFixture {
  _AttachmentHostFixture(this.root)
      : _databaseName = '${p.basename(root.path)}.db',
        _support = Directory(p.join(root.path, 'support'));

  final Directory root;
  final String _databaseName;
  final Directory _support;
  Database? _database;
  late DatabaseHelper store;
  late ChatAttachmentStorageService _attachments;

  /// Close the SQLite connection and build fresh services against the same data.
  Future<void> open() async {
    await _database?.close();
    store = DatabaseHelper(databaseName: _databaseName);
    _database = await store.database;
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    final services = await buildRuntimeHostServices(
      isWeb: false,
      storage: store,
      settingsRepository: AppSettingsRepository(preferences),
      appSupportDirectoryProvider: () async => _support,
    );
    _attachments = services.chatAttachmentStorageService!;
  }

  Future<void> dispose() async {
    final database = _database;
    if (database != null) {
      if (database.isOpen) await database.close();
      await databaseFactory.deleteDatabase(database.path);
    }
    await root.delete(recursive: true);
  }

  File originalFor(String id) => File(p.join(root.path, '$id-original.png'));

  File fileFor(ChatAttachment copy) => File(p.joinAll([
        _support.path,
        'agent',
        ...copy.localPath!.split('/').skip(1),
      ]));

  Future<ChatAttachment> imported(String id, {String? workspace}) async {
    final original = await originalFor(id).writeAsBytes(_originalBytes);
    final service = workspace == null
        ? _attachments
        : _attachments.forWorkspace(() async => workspace);
    return service.persistSelectedImage(
      attachment: ChatAttachment.image(
        localId: id,
        fileName: 'demo.png',
        mimeType: 'image/png',
        byteSize: _originalBytes.length,
        localPath: original.path,
        status: ChatAttachmentStatus.selected,
      ),
    );
  }

  Future<ChatAttachment> generated(String id) =>
      _attachments.persistGeneratedImageDataUrl(
        localId: id,
        fileName: 'generated.png',
        mimeType: 'image/png',
        dataUrl: 'data:image/png;base64,${base64Encode(_originalBytes)}',
      );

  Future<int> group(String title, {String? workspace}) =>
      store.insertGroup(ChatGroup(title: title, workspaceId: workspace));

  Future<_Pair> pair(int groupId, ChatAttachment copy) async {
    final question = await store.insertMessage(
        ChatMessage(
            role: MessageRole.user,
            text: 'Photo',
            status: MessageStatus.completed),
        groupId);
    await store.insertMessageAttachments(question, [copy]);
    final answer = await store.insertMessage(
        ChatMessage(
            role: MessageRole.assistant,
            text: 'Reply',
            status: MessageStatus.completed),
        groupId);
    return (question: question, answer: answer);
  }

  Future<bool> deletePair(int groupId, _Pair pair) =>
      store.deletePlainQuestionAndAnswer(
        groupId: groupId,
        questionId: pair.question,
        answerId: pair.answer,
        canDelete: () => true,
      );

  Future<void> reference(int groupId, ChatAttachment copy,
      _StoredAttachmentReference reference) async {
    final ref = copy.toJson();
    final result = ToolResult(
      toolName: 'generate_image',
      status: ToolExecutionStatus.success,
      data: {
        'generatedImages': [ref]
      },
    );
    switch (reference) {
      case _StoredAttachmentReference.messageMetadata:
        await store.insertMessage(
            ChatMessage(
              role: MessageRole.user,
              text: 'Image',
              referenceJson: {
                'attachments': [ref]
              },
            ),
            groupId);
      case _StoredAttachmentReference.transcript:
        final turnId = await _turn(groupId);
        await ChatEventRepository(store).appendUserMessage(
          turnId: turnId,
          groupId: groupId,
          content: 'Image',
          attachments: [copy],
        );
      case _StoredAttachmentReference.toolResultEvent:
        final turnId = await _turn(groupId);
        await ChatEventRepository(store).appendToolResult(
          turnId: turnId,
          groupId: groupId,
          content: 'Generated image',
          payloadJson: result.toJson(),
        );
      case _StoredAttachmentReference.toolResultMessage:
        await store.insertMessage(
            ChatMessage(
              role: MessageRole.assistant,
              contentType: MessageContentType.toolResult,
              text: 'Generated image',
              payloadJson: result.toJson(),
            ),
            groupId);
      case _StoredAttachmentReference.turnStep:
        final turnId = await _turn(groupId);
        await store.insertTurnStep(ChatTurnStep(
          turnId: turnId,
          stepIndex: 1,
          toolName: 'generate_image',
          toolArgsJson: const {},
          status: ChatTurnStepStatus.completed,
          resultJson: result.data,
        ));
      case _StoredAttachmentReference.artifact:
        final turnId = await _turn(groupId);
        final time = DateTime.now();
        await store.insertOrReplaceArtifactRecord(ArtifactRecord(
          artifactId: 'retained',
          groupId: groupId,
          title: 'Retained source',
          type: ArtifactType.html,
          sourcePath: copy.localPath!,
          originTurnId: turnId,
          createdAt: time,
          lastUpdatedAt: time,
        ));
    }
  }

  Future<int> _turn(int groupId) => store.insertTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.completed,
        userInput: 'View image',
      ));
}
