import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('version 19 runtime settings survive the effort column upgrade',
      () async {
    final name = 'effort-upgrade-${DateTime.now().microsecondsSinceEpoch}.db';
    final path = p.join(await getDatabasesPath(), name);
    final legacy =
        await openDatabase(path, version: 19, onCreate: (db, _) async {
      await db.execute('''CREATE TABLE session_runtime_configs (
        id INTEGER PRIMARY KEY AUTOINCREMENT, group_id INTEGER NOT NULL UNIQUE,
        provider_id TEXT NOT NULL, model_id TEXT NOT NULL, provider_style TEXT NOT NULL,
        side_provider_id TEXT, side_model_id TEXT, side_provider_style TEXT,
        updated_at INTEGER NOT NULL)''');
      await db.execute(
          'CREATE TABLE messages (id INTEGER PRIMARY KEY, group_id INTEGER, timestamp INTEGER)');
      await db.insert('session_runtime_configs', {
        'group_id': 42,
        'provider_id': 'openai',
        'model_id': 'gpt-5.4',
        'provider_style': 'openaiResponses',
        'updated_at': 1,
      });
    });
    await legacy.close();
    final helper = DatabaseHelper(databaseName: name);
    final db = await helper.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(path);
    });
    final runtime = (await helper.getSessionRuntimeConfigByGroup(42))!;
    expect(runtime.reasoningEffort, isNull);
    await helper
        .updateSessionRuntimeConfig(runtime.copyWith(reasoningEffort: 'high'));
    expect((await helper.getSessionRuntimeConfigByGroup(42))!.reasoningEffort,
        'high');
  });

  test('version 18 sessions upgrade without losing existing local data',
      () async {
    final databaseName =
        'database_helper_backend_migration_${DateTime.now().microsecondsSinceEpoch}.db';
    final path = p.join(await getDatabasesPath(), databaseName);
    final legacy = await openDatabase(
      path,
      version: 18,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE chat_groups (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            last_message_at INTEGER NOT NULL,
            system_prompt TEXT,
            is_summarized INTEGER NOT NULL DEFAULT 0,
            workspace_id TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            group_id INTEGER NOT NULL,
            text TEXT NOT NULL,
            role TEXT NOT NULL,
            timestamp INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'initial',
            reasoning_content TEXT,
            content_type TEXT NOT NULL DEFAULT 'plainText',
            payload_json TEXT,
            reference_json TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE chat_turns (
            id INTEGER PRIMARY KEY,
            group_id INTEGER NOT NULL,
            status TEXT NOT NULL
          )
        ''');
        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insert('chat_groups', {
          'id': 41,
          'title': '待审批的旧会话',
          'created_at': now,
          'last_message_at': now,
          'system_prompt': 'keep this prompt',
        });
        await db.insert('messages', {
          'id': 73,
          'group_id': 41,
          'text': '保留的消息',
          'role': 'assistant',
          'timestamp': now,
          'status': 'completed',
        });
        await db.insert('chat_turns', {
          'id': 97,
          'group_id': 41,
          'status': 'awaitingToolConfirmation',
        });
      },
    );
    await legacy.close();

    final upgraded = await DatabaseHelper(databaseName: databaseName).database;
    addTearDown(() async {
      await upgraded.close();
      await databaseFactory.deleteDatabase(path);
    });
    expect(await upgraded.getVersion(), greaterThan(18));
    final group =
        (await upgraded.query('chat_groups', where: 'id = 41')).single;
    final message = (await upgraded.query('messages', where: 'id = 73')).single;
    final pendingTurn =
        (await upgraded.query('chat_turns', where: 'id = 97')).single;

    expect(group['title'], '待审批的旧会话');
    expect(group['backend_id'], 'local_agent');
    expect(group['backend_session_id'], isNull);
    expect(message['text'], '保留的消息');
    expect(pendingTurn['status'], 'awaitingToolConfirmation');
  });

  test('ChatGroup backend metadata defaults and round-trips', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final legacy = ChatGroup.fromMap({
      'id': 8,
      'title': 'legacy',
      'created_at': now,
      'last_message_at': now,
    });
    expect(legacy.backendId, localAgentBackendId);
    expect(legacy.backendSessionId, isNull);

    final dsh = ChatGroup(
      title: 'external session',
      backendId: 'dsh',
      backendSessionId: 'dsh-thread-123',
    );
    final restored = ChatGroup.fromMap(dsh.toMap()
      ..['created_at'] = dsh.createdAt.millisecondsSinceEpoch
      ..['last_message_at'] = dsh.lastMessageAt.millisecondsSinceEpoch);
    expect(restored.backendId, 'dsh');
    expect(restored.backendSessionId, 'dsh-thread-123');
  });

  test(
      'DatabaseHelper creates turn, step, event, snapshot, runtime config and runtime marker tables with required indexes',
      () async {
    final helper = DatabaseHelper(
      databaseName: 'schema-${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await helper.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });

    // Check the installed schema. Equivalent migrations and index names can vary.
    final groups = await db.rawQuery('PRAGMA table_info(chat_groups)');
    expect(groups.map((column) => column['name']),
        isNot(contains('locked_provider_style')));
    final events = await db.rawQuery('PRAGMA table_info(chat_events)');
    final sequence =
        events.singleWhere((column) => column['name'] == 'sequence');
    expect(sequence['notnull'], 1);
    expect(sequence['type'], equalsIgnoringCase('INTEGER'));

    for (final table in [
      'session_context_snapshots',
      'session_runtime_configs',
      'session_runtime_markers',
    ]) {
      final indexes = await db.rawQuery(
        'SELECT name FROM pragma_index_list(?) WHERE partial = 0',
        [table],
      );
      final prefixes = <List<Object?>>[];
      for (final index in indexes) {
        final fields = await db.rawQuery(
          'SELECT name FROM pragma_index_info(?) ORDER BY seqno LIMIT 2',
          [index['name']],
        );
        prefixes.add(fields.map((row) => row['name']).toList());
      }
      expect(prefixes, contains(equals(['group_id', 'updated_at'])),
          reason: table);
    }

    final groupId =
        await helper.insertGroup(ChatGroup(title: 'agent loop schema group'));
    final turnId = await db.insert('chat_turns', {
      'group_id': groupId,
      'status': 'running',
      'user_input': '测试 agent turn',
      'goal_summary': '验证步骤账本',
      'iteration_count': 0,
      'tool_call_count': 0,
      'provider_style': 'openai_responses',
      'model_name': 'gpt-5.4',
      'provider_state_json': '{"response_id":"resp_123"}',
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });

    await db.insert('chat_turn_steps', {
      'turn_id': turnId,
      'step_index': 1,
      'provider_response_id': 'resp_123',
      'tool_name': 'search_chat_history',
      'tool_args_json': '{"query":"数据库版本"}',
      'status': 'planned',
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });

    await db.insert('chat_events', {
      'turn_id': turnId,
      'group_id': groupId,
      'sequence': 1,
      'event_type': 'userMessage',
      'role': 'user',
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });

    final duplicateKey = throwsA(isA<DatabaseException>().having(
      (error) => error.isUniqueConstraintError(),
      'unique constraint',
      true,
    ));
    await expectLater(
      db.insert('chat_events', {
        'turn_id': turnId,
        'group_id': groupId,
        'sequence': 1,
        'event_type': 'assistantTextDelta',
        'role': 'assistant',
        'created_at': DateTime.now().millisecondsSinceEpoch,
      }),
      duplicateKey,
    );

    await expectLater(
      db.insert('chat_turn_steps', {
        'turn_id': turnId,
        'step_index': 1,
        'tool_name': 'Write',
        'tool_args_json': '{"title":"数据库版本确认"}',
        'status': 'planned',
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }),
      duplicateKey,
    );

    await helper.deleteGroup(groupId);
  });

  test('DatabaseHelper can persist and update session context snapshots',
      () async {
    final helper =
        DatabaseHelper(databaseName: 'database_helper_snapshot_roundtrip.db');
    final groupId =
        await helper.insertGroup(ChatGroup(title: 'session snapshot group'));

    final snapshotId = await helper.insertSessionContextSnapshot(
      SessionContextSnapshot(
        groupId: groupId,
        summaryText: '当前目标：接入 SessionContextService',
        coveredUntilTurnId: 8,
        estimatedTokens: 90,
      ),
    );

    final created =
        await helper.getLatestSessionContextSnapshotByGroup(groupId);
    expect(created, isNotNull);
    expect(created!.id, snapshotId);
    expect(created.coveredUntilTurnId, 8);

    await helper.updateSessionContextSnapshot(
      created.copyWith(
        summaryText: '当前目标：接入 SessionContextService 并补测试',
        coveredUntilTurnId: 11,
        estimatedTokens: 120,
      ),
    );

    final updated =
        await helper.getLatestSessionContextSnapshotByGroup(groupId);
    expect(updated, isNotNull);
    expect(updated!.summaryText, contains('补测试'));
    expect(updated.coveredUntilTurnId, 11);
    expect(updated.estimatedTokens, 120);

    await helper.deleteGroup(groupId);
  });

  test('DatabaseHelper can persist and update session runtime markers',
      () async {
    final helper =
        DatabaseHelper(databaseName: 'database_helper_runtime_marker.db');
    final groupId =
        await helper.insertGroup(ChatGroup(title: 'runtime marker group'));

    final markerId = await helper.insertSessionRuntimeMarker(
      SessionRuntimeMarker(
        groupId: groupId,
        lastInjectedDate: '2026-04-24',
      ),
    );

    final created = await helper.getLatestSessionRuntimeMarkerByGroup(groupId);
    expect(created, isNotNull);
    expect(created!.id, markerId);
    expect(created.lastInjectedDate, '2026-04-24');

    await helper.updateSessionRuntimeMarker(
      created.copyWith(
        lastInjectedDate: '2026-04-25',
      ),
    );

    final updated = await helper.getLatestSessionRuntimeMarkerByGroup(groupId);
    expect(updated, isNotNull);
    expect(updated!.lastInjectedDate, '2026-04-25');

    await helper.deleteGroup(groupId);
  });

  test('DatabaseHelper can persist and update session runtime configs',
      () async {
    final helper =
        DatabaseHelper(databaseName: 'database_helper_runtime_config.db');
    final groupId =
        await helper.insertGroup(ChatGroup(title: 'runtime config group'));

    final configId = await helper.insertSessionRuntimeConfig(
      SessionRuntimeConfig(
        groupId: groupId,
        providerId: 'openai',
        modelId: 'gpt-5.4',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        sideProviderId: 'anthropic',
        sideModelId: 'claude-haiku',
        sideProviderStyle: ChatTurnProviderStyle.anthropicMessages,
      ),
    );

    final created = await helper.getSessionRuntimeConfigByGroup(groupId);
    expect(created, isNotNull);
    expect(created!.id, configId);
    expect(created.providerId, 'openai');
    expect(created.modelId, 'gpt-5.4');
    expect(created.sideProviderId, 'anthropic');
    expect(created.sideModelId, 'claude-haiku');
    expect(created.sideProviderStyle, ChatTurnProviderStyle.anthropicMessages);

    await helper.updateSessionRuntimeConfig(
      created.copyWith(
        providerId: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
        clearSideProviderId: true,
        clearSideModelId: true,
        clearSideProviderStyle: true,
      ),
    );

    final updated = await helper.getSessionRuntimeConfigByGroup(groupId);
    expect(updated, isNotNull);
    expect(updated!.providerId, 'anthropic');
    expect(updated.modelId, 'claude-sonnet-4-5');
    expect(updated.providerStyle, ChatTurnProviderStyle.anthropicMessages);
    expect(updated.sideProviderId, isNull);
    expect(updated.sideModelId, isNull);
    expect(updated.sideProviderStyle, isNull);

    await helper.deleteGroup(groupId);
  });

  test(
      'DatabaseHelper upgrades v9 db with a hard reset and recreates runtime config tables',
      () async {
    const dbName = 'database_helper_upgrade_v9_to_v17.db';
    final dbPath = p.join(await getDatabasesPath(), dbName);
    await databaseFactory.deleteDatabase(dbPath);

    final seedDb = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 9,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE chat_groups (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              last_message_at INTEGER NOT NULL,
              system_prompt TEXT,
              is_summarized INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE messages (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              group_id INTEGER NOT NULL,
              text TEXT NOT NULL,
              role TEXT NOT NULL,
              timestamp INTEGER NOT NULL,
              status TEXT NOT NULL DEFAULT 'initial',
              reasoning_content TEXT,
              content_type TEXT NOT NULL DEFAULT 'plainText',
              payload_json TEXT,
              reference_json TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE chat_turns (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              group_id INTEGER NOT NULL,
              status TEXT NOT NULL,
              user_input TEXT NOT NULL,
              goal_summary TEXT,
              iteration_count INTEGER NOT NULL DEFAULT 0,
              tool_call_count INTEGER NOT NULL DEFAULT 0,
              provider_style TEXT,
              model_name TEXT,
              provider_state_json TEXT,
              final_response_text TEXT,
              stop_reason TEXT,
              error_message TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              completed_at INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE chat_turn_steps (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              turn_id INTEGER NOT NULL,
              step_index INTEGER NOT NULL,
              provider_response_id TEXT,
              provider_call_id TEXT,
              tool_name TEXT NOT NULL,
              tool_args_json TEXT NOT NULL,
              status TEXT NOT NULL,
              result_summary TEXT,
              result_json TEXT,
              error_code TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              completed_at INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE chat_events (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              turn_id INTEGER NOT NULL,
              group_id INTEGER NOT NULL,
              sequence INTEGER NOT NULL,
              event_type TEXT NOT NULL,
              role TEXT,
              status TEXT,
              content TEXT,
              payload_json TEXT,
              created_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE UNIQUE INDEX idx_chat_turn_steps_turn_id_step_index
            ON chat_turn_steps(turn_id, step_index)
          ''');
          await db.execute('''
            CREATE UNIQUE INDEX idx_chat_events_turn_id_sequence
            ON chat_events(turn_id, sequence)
          ''');
        },
      ),
    );
    await seedDb.close();

    final helper = DatabaseHelper(databaseName: dbName);
    final db = await helper.database;
    final snapshotTables = await db.rawQuery("""
      SELECT name FROM sqlite_master
      WHERE type = 'table' AND name IN ('session_context_snapshots', 'session_runtime_configs', 'session_runtime_markers')
      ORDER BY name
    """);
    expect(
      snapshotTables.map((row) => row['name']).toList(),
      [
        'session_context_snapshots',
        'session_runtime_configs',
        'session_runtime_markers',
      ],
    );

    final groups = await db.query('chat_groups');
    expect(groups, isEmpty);
  });

  test('memoizes concurrent database opens, installs composite indexes, and reopens after close',
      () async {
    final name = 'memoize-open-${DateTime.now().microsecondsSinceEpoch}.db';
    final path = p.join(await getDatabasesPath(), name);
    final helper = DatabaseHelper(databaseName: name);
    addTearDown(() async {
      await helper.close();
      await databaseFactory.deleteDatabase(path);
    });

    final opened = await Future.wait([
      helper.database,
      helper.database,
      helper.database,
    ]);
    expect(identical(opened[0], opened[1]), isTrue);
    expect(identical(opened[1], opened[2]), isTrue);

    final indexes = await opened.first.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index' "
      "AND name IN ('idx_chat_turns_group_status', 'idx_personal_tasks_status_window')",
    );
    expect(
      indexes.map((row) => row['name']).toSet(),
      {'idx_chat_turns_group_status', 'idx_personal_tasks_status_window'},
    );

    await helper.close();
    expect(opened.first.isOpen, isFalse);
    final reopened = await helper.database;
    expect(reopened.isOpen, isTrue);
  });

  test('batched message queries hydrate attachments and break timestamp ties by id',
      () async {
    final name = 'batch-messages-${DateTime.now().microsecondsSinceEpoch}.db';
    final path = p.join(await getDatabasesPath(), name);
    final helper = DatabaseHelper(databaseName: name);
    addTearDown(() async {
      await helper.close();
      await databaseFactory.deleteDatabase(path);
    });

    final groupId = await helper.insertGroup(ChatGroup(title: 'Batch group'));
    final sameTime = DateTime(2026, 6, 1, 12, 0, 0);
    final m1 = await helper.insertMessage(
      ChatMessage(text: 'first', role: MessageRole.user, timestamp: sameTime),
      groupId,
    );
    final m2 = await helper.insertMessage(
      ChatMessage(text: 'second', role: MessageRole.assistant, timestamp: sameTime),
      groupId,
    );
    final m3 = await helper.insertMessage(
      ChatMessage(text: 'third', role: MessageRole.user, timestamp: sameTime),
      groupId,
    );
    await helper.insertMessageAttachments(m1, [
      ChatAttachment.image(
        localId: 'att-1',
        fileName: 'a.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
      ),
    ]);
    await helper.insertMessageAttachments(m3, [
      ChatAttachment.image(
        localId: 'att-3',
        fileName: 'c.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
      ),
    ]);

    final all = await helper.getMessagesByGroup(groupId);
    expect(all.map((m) => m.id).toList(), [m1, m2, m3]);
    expect(all[0].attachments.map((a) => a.localId), ['att-1']);
    expect(all[1].attachments, isEmpty);
    expect(all[2].attachments.map((a) => a.localId), ['att-3']);

    final latestTwo = await helper.getMessagesByGroupWithPagination(
      groupId: groupId,
      limit: 2,
      offset: 0,
    );
    expect(latestTwo.map((m) => m.id).toList(), [m2, m3]);
    expect(latestTwo.last.attachments.map((a) => a.localId), ['att-3']);

    final oldestOne = await helper.getMessagesByGroupWithPagination(
      groupId: groupId,
      limit: 2,
      offset: 2,
    );
    expect(oldestOne.map((m) => m.id).toList(), [m1]);
    expect(oldestOne.single.attachments.map((a) => a.localId), ['att-1']);
  });

  test('atomic turn counter/column updates and atomic event append handle concurrent writes',
      () async {
    final name = 'atomic-ops-${DateTime.now().microsecondsSinceEpoch}.db';
    final path = p.join(await getDatabasesPath(), name);
    final helper = DatabaseHelper(databaseName: name);
    addTearDown(() async {
      await helper.close();
      await databaseFactory.deleteDatabase(path);
    });

    final groupId = await helper.insertGroup(ChatGroup(title: 'Atomic group'));
    final turnId = await helper.insertTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.running,
      userInput: 'concurrent',
    ));

    await Future.wait([
      for (var i = 0; i < 6; i++)
        helper.incrementTurnCounters(turnId, toolCallDelta: 1),
      helper.updateTurnColumns(turnId, {
        'status': ChatTurnStatus.awaitingToolConfirmation.name,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }),
      for (var i = 0; i < 6; i++)
        helper.appendEventAtomically(
          turnId: turnId,
          groupId: groupId,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'result-$i',
        ),
    ]);

    final turn = (await helper.getTurn(turnId))!;
    expect(turn.toolCallCount, 6);
    expect(turn.status, ChatTurnStatus.awaitingToolConfirmation);
    final events = await helper.getEventsByTurn(turnId);
    expect(events.map((e) => e.sequence).toList(), [1, 2, 3, 4, 5, 6]);
  });
}
