import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_library.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalChatHistory history;
  late SharedPreferences preferences;
  late ArtifactLibrary library;
  late int owner;
  const path = '/workspaces/shared/artifacts/notes.html';
  const original = '0123456789abcdef0123456789abcdef';
  const replacement = 'fedcba9876543210fedcba9876543210';
  const creation = {
    'artifactId': 'notes',
    'title': '周报',
    'sourcePath': path,
    'type': 'html',
  };

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    final storage = DatabaseHelper(
        databaseName: 'library-${DateTime.now().microsecondsSinceEpoch}.db');
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    history = storage;
    library = ArtifactLibrary(history, preferences);
    owner = await history
        .insertGroup(ChatGroup(title: 'Team A', workspaceId: 'shared'));
  });

  Future<int> result(String name, Map<String, dynamic> data,
          {int? group,
          ToolExecutionStatus status = ToolExecutionStatus.success}) =>
      history.insertMessage(
          ChatMessage(
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            timestamp: DateTime(2026),
            text: 'not searchable',
            contentType: MessageContentType.toolResult,
            payloadJson:
                ToolResult(toolName: name, data: data, status: status).toJson(),
          ),
          group ?? owner);

  test(
      'local, distinct saved creations sort by last change and keep favorites across edits',
      () async {
    final second = await history
        .insertGroup(ChatGroup(title: 'Team B', workspaceId: 'shared'));
    final remote = await history
        .insertGroup(ChatGroup(title: 'Remote', backendId: 'external'));
    final invalid = await history.insertGroup(
        ChatGroup(title: 'Bad binding', backendSessionId: 'external'));
    await result('create_visualization', creation);
    await result(
        'create_visualization', {...creation, 'sourcePath': '$path-2.html'},
        group: second);
    await result('create_visualization', creation, group: remote);
    await result('create_visualization', creation, group: invalid);
    await result('create_application', {...creation, 'instanceId': 'invalid'});
    await result('create_visualization', creation,
        status: ToolExecutionStatus.failure);
    await result('Write', {'filePath': '/workspaces/shared/report.html'});

    final items = await library.list();
    expect(items.map((entry) => entry.owner.id), [second, owner]);
    expect(items.last.matches('周报 team a'), isTrue);
    expect(items.last.matches('shared'), isFalse);
    expect(items.last.matches('not searchable'), isFalse);
    expect(await library.setFavorite(items.last, true), isTrue);
    expect(preferences.getKeys().single,
        matches(r'^library\.favorite\.\d+\.\d+$'));
    await result('Edit', {'filePath': path});
    expect(await library.resolve(items.last), isNull);
    await preferences.reload();
    final reopened = ArtifactLibrary(history, preferences);
    final edited = await reopened.list();
    expect(edited.first.owner.id, owner);
    expect(reopened.isFavorite(edited.first), isTrue);
    expect(reopened.isFavorite(edited.last), isFalse);
    expect(await reopened.list(cancelled: () => true), isEmpty);
    expect(reopened.isFavorite(edited.first), isTrue);

    await history.deleteGroup(owner);
    expect(await reopened.resolve(edited.first), isNull);
    expect((await reopened.list()).single.owner.id, second);
    expect(preferences.getKeys(), isEmpty);
  });

  test(
      'replacement has a fresh identity and deleted applications cannot return by a write',
      () async {
    await result('create_application', {
      ...creation,
      'instanceId': original,
      'uses': ['chat']
    });
    final first = (await library.list()).single;
    expect(first.file.application!.source, isNull);
    await library.setFavorite(first, true);
    await result('Edit', {'filePath': path});
    final edited = (await library.list()).single;
    expect(edited.key, first.key);
    expect(library.isFavorite(edited), isTrue);
    const newer = '/workspaces/shared/artifacts/next.html';
    await result('create_application', {
      ...creation,
      'sourcePath': newer,
      'instanceId': replacement,
      'replacesInstanceId': original,
    });
    expect(await library.resolve(edited), isNull);
    final current = (await library.list()).single;
    expect(library.isFavorite(current), isFalse);
    expect(current.file.application!.instanceId, replacement);
    expect((await loadConversationFiles(history, owner)), hasLength(2));

    await result('Delete', {'filePath': newer});
    await result('Write', {'filePath': newer});
    expect(await library.resolve(current), isNull);
    expect(await library.list(), isEmpty);
  });

  test(
      'opening reuses sandbox and version checks, browsing does not read a file',
      () async {
    final dir = await Directory.systemTemp.createTemp('library-');
    addTearDown(() => dir.delete(recursive: true));
    final root = FileToolRootService(rootDirectory: dir);
    final created = await ArtifactFileStorageService(
      rootDirectory: dir,
      workspaceIdResolver: (_) async => 'shared',
    ).saveArtifactSource(
        groupId: owner,
        artifactId: 'notes',
        title: '周报',
        type: ArtifactType.html,
        source: '<p>verified</p>');
    final file = root.resolveFile(created.sourcePath.substring(1));
    final stat = await file.stat();
    await result('create_visualization', {
      ...created.toJson(),
      'fileVersion': {
        'sizeBytes': stat.size,
        'modifiedAtMillis': stat.modified.millisecondsSinceEpoch
      },
    });
    final entry = (await library.list()).single;
    expect((await entry.readVisual(root)).source, '<p>verified</p>');
    await file.writeAsString('different file');
    await expectLater(
        entry.readVisual(root), throwsA(isA<FileSystemException>()));
    await file.delete();
    expect((await library.list()).single.key, entry.key);
    await expectLater(
        entry.readVisual(root), throwsA(isA<FileSystemException>()));
  });

  test('skips conversations with no artifact creations when listing catalog',
      () async {
    final underlying = DatabaseHelper(
      databaseName: 'library-skip-${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await underlying.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    final artifactGroup = await underlying
        .insertGroup(ChatGroup(title: 'Has Artifact', workspaceId: 'shared'));
    for (var i = 0; i < 30; i++) {
      final plainGroup =
          await underlying.insertGroup(ChatGroup(title: 'Plain $i'));
      await underlying.insertMessage(
        ChatMessage(
          role: MessageRole.user,
          text: 'Hello $i',
          timestamp: DateTime(2026),
        ),
        plainGroup,
      );
      await underlying.insertMessage(
        ChatMessage(
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          timestamp: DateTime(2026),
          text: 'write',
          contentType: MessageContentType.toolResult,
          payloadJson: ToolResult(
            toolName: 'Write',
            status: ToolExecutionStatus.success,
            data: {'filePath': '/workspaces/shared/plain-$i.md'},
          ).toJson(),
        ),
        plainGroup,
      );
    }
    await underlying.insertMessage(
      ChatMessage(
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: DateTime(2026),
        text: 'visual',
        contentType: MessageContentType.toolResult,
        payloadJson: const ToolResult(
          toolName: 'create_visualization',
          status: ToolExecutionStatus.success,
          data: creation,
        ).toJson(),
      ),
      artifactGroup,
    );

    final counting = _CountingArtifactHistory(underlying);
    final fastLibrary = ArtifactLibrary(counting, preferences);
    final items = await fastLibrary.list();
    expect(items.map((e) => e.owner.id), [artifactGroup]);
    expect(counting.scannedGroups, [artifactGroup]);
  });
}

class _CountingArtifactHistory implements LocalChatHistory {
  _CountingArtifactHistory(this._inner);
  final DatabaseHelper _inner;
  final List<int> scannedGroups = [];

  @override
  Future<Set<int>> groupsWithToolResults({
    required Set<String> toolNames,
    bool successOnly = true,
  }) =>
      _inner.groupsWithToolResults(
        toolNames: toolNames,
        successOnly: successOnly,
      );

  @override
  Future<List<ChatGroup>> getAllGroups() => _inner.getAllGroups();

  @override
  Future<ChatGroup?> getGroupById(int id) => _inner.getGroupById(id);

  @override
  Stream<Map<String, dynamic>> historyToolResults(
    int groupId, {
    required Set<String> toolNames,
    Set<String> payloadValues = const {},
    bool includeOpeningMessage = false,
  }) {
    scannedGroups.add(groupId);
    return _inner.historyToolResults(
      groupId,
      toolNames: toolNames,
      payloadValues: payloadValues,
      includeOpeningMessage: includeOpeningMessage,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
