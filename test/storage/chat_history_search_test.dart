import 'dart:convert';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final web in [false, true]) {
    group(web ? 'Web search' : 'SQLite search', () {
      late ChatStorage storage;
      late int group;
      late ToolExecutor executor;

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          storage = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final helper = DatabaseHelper(
              databaseName:
                  'history-search-${DateTime.now().microsecondsSinceEpoch}.db');
          final db = await helper.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          storage = helper;
        }
        group = await storage.insertGroup(ChatGroup(title: 'A'));
        executor = ToolExecutor(chatStorage: storage);
      });

      test(
          'drawer searches local questions and final answers across groups only',
          () async {
        final history = storage as LocalChatHistory;
        final other = await storage.insertGroup(ChatGroup(title: 'B'));
        final remote = await storage
            .insertGroup(ChatGroup(title: 'R', backendId: 'remote'));
        final time = DateTime(2025);
        Future<int> add(int id, MessageRole role,
                {bool finalAnswer = false,
                MessageContentType type = MessageContentType.plainText}) =>
            storage.insertMessage(
                ChatMessage(
                  role: role,
                  text: '${'🐬' * 50}Été %_[]',
                  timestamp: time,
                  contentType: type,
                  status: MessageStatus.completed,
                  payloadJson: finalAnswer ? {'isFinalAnswer': true} : null,
                ),
                id);
        final question = await add(group, MessageRole.user);
        final answer =
            await add(other, MessageRole.assistant, finalAnswer: true);
        await add(other, MessageRole.assistant);
        await add(group, MessageRole.system);
        await add(group, MessageRole.assistant,
            type: MessageContentType.toolResult);
        await add(remote, MessageRole.user);
        final groups = await storage.getAllGroups();
        final hits = await history.searchBodies(groups, 'été %_[]');
        expect(hits.map((hit) => hit.messageId), [answer, question]);
        expect(hits.first.group.id, other);
        expect(hits.first.excerpt, endsWith('Été %_[]'));
        expect(hits.first.excerpt.runes, isNot(contains(0xfffd)));
        expect(await history.searchBodies(groups, 'été', cancelled: () => true),
            isEmpty);
      });

      test('tool and drawer return only user text and delivered answers',
          () async {
        final time = DateTime(2026);
        Future<int> add(
          String text, {
          MessageRole role = MessageRole.assistant,
          MessageContentType type = MessageContentType.plainText,
          MessageStatus status = MessageStatus.completed,
          bool terminal = false,
        }) =>
            storage.insertMessage(
              ChatMessage(
                role: role,
                text: text,
                timestamp: time,
                contentType: type,
                status: status,
                payloadJson: {
                  'agentTurnId': 1,
                  if (terminal) 'isFinalAnswer': true,
                },
              ),
              group,
            );
        final question = await add('帮我确认活动地点', role: MessageRole.user);
        final answer = await add('活动地点在北门', terminal: true);
        await add('已在检索活动地点');
        await add('活动地点', role: MessageRole.system);
        for (final type in MessageContentType.values) {
          if (type != MessageContentType.plainText) {
            await add('活动地点', type: type);
          }
        }
        for (final status in MessageStatus.values) {
          if (status != MessageStatus.completed) {
            await add('活动地点', status: status, terminal: true);
          }
        }
        final result = await executor.executeSearchChatHistory(
            groupId: group, queries: ['活动地点'], maxResults: 2);
        final ids = (result.data['matches'] as List).map((m) => m['id']);
        expect(ids, [answer, question]);
        final history = storage as LocalChatHistory;
        final hits =
            await history.searchBodies(await storage.getAllGroups(), '活动地点');
        expect(hits.map((m) => m.messageId), [answer, question]);
        final messages = await storage.messagesForSearch(group).toList();
        expect(messages.map((m) => m.id), [answer, question]);
        expect(messages.every((m) => m.payloadJson == null), isTrue);
        // Search filtering never deletes or hides the original tool timeline.
        final page = await history.historyPage(group);
        expect(
            page.messages
                .any((m) => m.contentType == MessageContentType.toolResult),
            isTrue);
      });

      test(
          'history cursor keeps turns whole across equal timestamps and new rows',
          () async {
        final history = storage as LocalChatHistory;
        final time = DateTime(2025);
        Future<int> add(MessageRole role) => storage.insertMessage(
            ChatMessage(role: role, text: 'body', timestamp: time), group);
        final oldId = await add(MessageRole.user);
        final hit = await add(MessageRole.assistant);
        final questionId = await add(MessageRole.user);
        final recent = [
          questionId,
          for (var i = 0; i < 6; i++) await add(MessageRole.assistant),
        ];
        // Both limits land inside the same turn. The cursor must keep it whole.
        for (final limit in [1, recent.length - 1]) {
          final page = await history.historyPage(group, limit: limit);
          expect(page.messages.map((m) => m.id), recent);
          expect(page.hasMore, isTrue);
        }
        final page = await history.historyPage(group, limit: 2);
        final newest = await add(MessageRole.user);
        final older = await history.historyPage(
          group,
          before: page.messages.first,
          limit: 1,
        );
        expect(older.messages.map((m) => m.id), [oldId, hit]);
        expect(older.hasMore, isFalse);
        final window = await history.historyWindow(
          group,
          aroundMessageId: hit,
          limit: 2,
        );
        expect(window!.messages.map((m) => m.id), [oldId, hit]);
        expect(window.hasNewer, isTrue);
        final missing =
            await history.historyWindow(group, aroundMessageId: -1, limit: 2);
        expect(missing, isNull);
        final fallback = await history.historyPage(group, limit: 2);
        expect(fallback.messages.map((m) => m.id), [...recent, newest]);
        expect(fallback.hasMore, isTrue);
      });

      test(
          'finds a literal multilingual hit beyond the initial page and cursor buffer',
          () async {
        const term = r"Été 费用 %_[]'\.*🐬";
        final oldId = await storage.insertMessage(
            ChatMessage(
              text: '${"🐬" * 300}《$term》总计 120 元${"🐬" * 300}',
              role: MessageRole.assistant,
              status: MessageStatus.completed,
              payloadJson: const {'isFinalAnswer': true},
              timestamp: DateTime(2025),
              reasoningContent: 'private',
              referenceJson: const {
                'attachments': ['private']
              },
            ),
            group);
        final other = await storage.insertGroup(ChatGroup(title: 'B'));
        await storage.insertMessage(
            ChatMessage(text: term, role: MessageRole.user), other);
        final replies = List.generate(45, (i) => 'Later reply $i');
        for (var i = 0; i < replies.length; i++) {
          await storage.insertMessage(
              ChatMessage(
                text: replies[i],
                role: MessageRole.assistant,
                status: MessageStatus.completed,
                payloadJson: const {'isFinalAnswer': true},
                timestamp: DateTime(2026, 1, 1, 0, i),
              ),
              group);
        }
        final result = await executor.executeSearchChatHistory(
            groupId: group, queries: ['  ${term.toLowerCase()}  ']);
        final hit = (result.data['matches'] as List).single as Map;
        expect(hit['id'], oldId);
        expect(hit['role'], 'assistant');
        expect(hit['timestamp'], DateTime(2025).toIso8601String());
        final text = hit['text'] as String;
        expect(text, contains('《$term》总计 120 元'));
        expect(text, startsWith('…'));
        expect(text, endsWith('…'));
        expect(text.length, lessThanOrEqualTo(242));
        expect(utf8.decode(utf8.encode(text)), text);
        final oldest = await storage.messagesForSearch(group).last;
        expect(oldest.attachments, isEmpty);
        expect(oldest.referenceJson, isNull);
        expect(oldest.reasoningContent, isNull);
        final page = await storage.getMessagesByGroup(group);
        expect(page, isNotEmpty);
        final allText = [oldest.text, ...replies];
        expect(page.map((m) => m.text),
            allText.skip(allText.length - page.length));
        // Prove the hit is outside an explicitly bounded history window.
        for (final limit in [3, 11]) {
          final window = await storage.getMessagesByGroupWithPagination(
            groupId: group,
            limit: limit,
            offset: 0,
          );
          expect(
              window.map((m) => m.text), replies.skip(replies.length - limit));
        }
      });

      test('keeps identical prior questions and excludes the current turn',
          () async {
        final timestamp = DateTime(2026);
        const question = '之前定了什么目标？';
        Future<int> write(String text, MessageRole role,
                {bool terminal = false}) =>
            storage.insertMessage(
                ChatMessage(
                    text: text,
                    role: role,
                    timestamp: timestamp,
                    status: MessageStatus.completed,
                    payloadJson: terminal ? {'isFinalAnswer': true} : null),
                group);
        final prior = await write(question, MessageRole.user);
        final answer =
            await write('目标是 10%', MessageRole.assistant, terminal: true);
        final current = await write(question, MessageRole.user);
        final second = await write('找目标', MessageRole.user);
        await write('正在检索目标', MessageRole.assistant);
        final handler = buildDefaultToolRuntimeRegistry(toolExecutor: executor)
            .findHandler('search_chat_history')!;
        final result = await handler.execute(ToolExecutionContext(
            groupId: group,
            toolName: 'search_chat_history',
            arguments: const {'query': '目标', 'maxResults': 2},
            history: const [],
            currentTurnEvents: [
              for (final id in [current, second])
                ChatEvent(
                  groupId: group,
                  turnId: 3,
                  eventType: ChatEventType.userMessage,
                  sequence: id,
                  payloadJson: {'userMessageKind': 'start', 'messageId': id},
                ),
            ],
            now: timestamp));
        final found = result.data['matches'] as List;
        expect(found.map((row) => row['id']), [answer, prior]);
        expect(found.map((row) => row['text']), ['目标是 10%', question]);
      });

      test('uses timestamp then ID and caps matches before reading all rows',
          () async {
        for (var i = 0; i < 13; i++) {
          await storage.insertMessage(
              ChatMessage(
                  text: 'result $i',
                  role: MessageRole.user,
                  timestamp: DateTime(2026, 1, 13 - i)),
              group);
        }
        final result = await executor.executeSearchChatHistory(
            groupId: group, queries: ['RESULT'], maxResults: 90);
        expect(result.data['matchCount'], 10);
        expect((result.data['matches'] as List).first['text'], 'result 0');
        final absent = await executor
            .executeSearchChatHistory(groupId: group, queries: ['%']);
        expect(absent.data['matches'], isEmpty);
      });

      test('keeps search index consistent across edits, status changes and deletes',
          () async {
        final history = storage as LocalChatHistory;
        final time = DateTime(2026, 2, 1);
        final userId = await storage.insertMessage(
          ChatMessage(
            text: 'Initial Alpha Query',
            role: MessageRole.user,
            timestamp: time,
            status: MessageStatus.completed,
          ),
          group,
        );
        final draftId = await storage.insertMessage(
          ChatMessage(
            text: 'Streaming Draft Beta',
            role: MessageRole.assistant,
            timestamp: time,
            status: MessageStatus.generating,
            payloadJson: const {'isFinalAnswer': true},
          ),
          group,
        );

        final groups = await storage.getAllGroups();
        expect(
          (await history.searchBodies(groups, 'beta')).map((h) => h.messageId),
          isEmpty,
        );

        // Transitioning to completed final answer enters the search index.
        await storage.updateMessageStatus(draftId, MessageStatus.completed);
        expect(
          (await history.searchBodies(groups, 'beta')).map((h) => h.messageId),
          [draftId],
        );

        // Editing text updates the search index and drops the old term.
        await storage.updateMessage(userId, 'Updated Gamma Phrase');
        expect(
          (await history.searchBodies(groups, 'alpha')).map((h) => h.messageId),
          isEmpty,
        );
        expect(
          (await history.searchBodies(groups, 'gamma')).map((h) => h.messageId),
          [userId],
        );

        // Structured update removing final-answer marker evicts it from search.
        await storage.updateStructuredMessage(
          draftId,
          text: 'Streaming Draft Beta',
          status: MessageStatus.completed,
          contentType: MessageContentType.plainText,
          payloadJson: jsonEncode({'agentTurnId': 9}),
        );
        expect(
          (await history.searchBodies(groups, 'beta')).map((h) => h.messageId),
          isEmpty,
        );

        // Deleting a message removes it from both drawer and tool search.
        await storage.deleteMessage(userId);
        expect(await history.searchBodies(groups, 'gamma'), isEmpty);
        final toolResult = await executor.executeSearchChatHistory(
          groupId: group,
          queries: ['gamma'],
        );
        expect(toolResult.data['matches'], isEmpty);
      });
    });
  }

  group('SQLite search and tool-result index', () {
    test('upgrades version 24 by backfilling search and tool indexes',
        () async {
      final filename =
          'v24-index-upgrade-${DateTime.now().microsecondsSinceEpoch}.db';
      var helper = DatabaseHelper(databaseName: filename);
      var db = await helper.database;
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(db.path);
      });
      final groupId = await helper.insertGroup(ChatGroup(title: 'Legacy'));
      final time = DateTime(2026, 3, 1);
      final msgId = await helper.insertMessage(
        ChatMessage(
          text: '升级前的独特关键词 QuantumLeap',
          role: MessageRole.assistant,
          timestamp: time,
          status: MessageStatus.completed,
          payloadJson: const {'isFinalAnswer': true},
        ),
        groupId,
      );
      await helper.insertMessage(
        ChatMessage(
          text: 'artifact',
          role: MessageRole.assistant,
          timestamp: time,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: const {
            'toolName': 'create_visualization',
            'status': 'success',
            'data': {
              'artifactId': 'v1',
              'title': '旧图',
              'sourcePath': '/workspaces/s/artifacts/v1.html',
              'type': 'html',
            },
          },
        ),
        groupId,
      );

      // Simulate a pre-v25 database by dropping the derived tables.
      await db.execute('DROP TABLE IF EXISTS message_search_fts');
      await db.execute('DROP TABLE IF EXISTS message_search_index');
      await db.execute('DROP TABLE IF EXISTS message_tool_result_index');
      await db.setVersion(24);
      await db.close();

      helper = DatabaseHelper(databaseName: filename);
      db = await helper.database;
      expect(await db.getVersion(), DatabaseHelper.schemaVersion);

      final hits = await helper.searchBodies(
        await helper.getAllGroups(),
        'quantumleap',
      );
      expect(hits.map((h) => h.messageId), [msgId]);
      expect(
        await helper.groupsWithToolResults(
          toolNames: const {'create_visualization'},
        ),
        {groupId},
      );

      // Rebuild from messages preserves identical results.
      await helper.rebuildMessageIndexes();
      final rebuiltHits = await helper.searchBodies(
        await helper.getAllGroups(),
        '独特关键词',
      );
      expect(rebuiltHits.map((h) => h.messageId), [msgId]);
      expect(
        await helper.groupsWithToolResults(
          toolNames: const {'create_visualization'},
        ),
        {groupId},
      );
    });

    test('uses derived indexes without scanning full messages table on large DB',
        () async {
      final helper = DatabaseHelper(
        databaseName:
            'large-index-plan-${DateTime.now().microsecondsSinceEpoch}.db',
      );
      final db = await helper.database;
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(db.path);
      });
      final targetGroup = await helper.insertGroup(ChatGroup(title: 'Target'));
      final noiseGroups = <int>[];
      for (var i = 0; i < 20; i++) {
        noiseGroups.add(await helper.insertGroup(ChatGroup(title: 'Noise $i')));
      }
      final base = DateTime(2026, 4, 1);
      final needleId = await helper.insertMessage(
        ChatMessage(
          text: 'NeedleMarker2026 唯一命中内容',
          role: MessageRole.assistant,
          timestamp: base,
          status: MessageStatus.completed,
          payloadJson: const {'isFinalAnswer': true},
        ),
        targetGroup,
      );
      await helper.insertMessage(
        ChatMessage(
          text: 'artifact',
          role: MessageRole.assistant,
          timestamp: base,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: const {
            'toolName': 'create_application',
            'status': 'success',
            'data': {'artifactId': 'a1', 'sourcePath': '/workspaces/s/a1.html'},
          },
        ),
        targetGroup,
      );
      // Bulk-insert noise rows and rebuild indexes to simulate a large DB.
      await db.transaction((tx) async {
        final batch = tx.batch();
        for (var i = 0; i < 600; i++) {
          final gid = noiseGroups[i % noiseGroups.length];
          final ts = base.add(Duration(seconds: i + 1)).millisecondsSinceEpoch;
          batch.insert('messages', {
            'group_id': gid,
            'text': 'Routine discussion entry number $i',
            'role': 'user',
            'timestamp': ts,
            'status': 'completed',
            'content_type': 'plainText',
          });
          batch.insert('messages', {
            'group_id': gid,
            'text': 'tool output',
            'role': 'assistant',
            'timestamp': ts,
            'status': 'completed',
            'content_type': 'toolResult',
            'payload_json':
                '{"toolName":"Read","status":"success","data":{"path":"/workspaces/s/$i.txt"}}',
          });
        }
        await batch.commit(noResult: true);
      });
      await helper.rebuildMessageIndexes();

      final hits = await helper.searchBodies(
        await helper.getAllGroups(),
        'needlemarker2026',
      );
      expect(hits.map((h) => h.messageId), [needleId]);
      expect(
        await helper.groupsWithToolResults(
          toolNames: const {'create_application'},
        ),
        {targetGroup},
      );

      // Verify SQLite query plans use the derived indexes instead of scanning messages.
      final toolPlan = await db.rawQuery('''
        EXPLAIN QUERY PLAN
        SELECT m.id FROM message_tool_result_index i
        JOIN messages m ON m.id = i.message_id
        WHERE i.group_id = ? AND i.tool_name IN ('create_application')
        ORDER BY i.timestamp, i.message_id
      ''', [targetGroup]);
      final toolPlanText =
          toolPlan.map((row) => row['detail'].toString()).join(' | ');
      expect(toolPlanText, contains('idx_tool_result_group_tool_time'));
      expect(toolPlanText, isNot(contains('SCAN m')));

      final searchPlan = await db.rawQuery('''
        EXPLAIN QUERY PLAN
        SELECT s.message_id FROM message_search_index s
        JOIN messages m ON m.id = s.message_id
        WHERE s.group_id = ? AND instr(s.search_text, ?) > 0
        ORDER BY s.timestamp DESC, s.message_id DESC
      ''', [targetGroup, 'needlemarker2026']);
      final searchPlanText =
          searchPlan.map((row) => row['detail'].toString()).join(' | ');
      expect(searchPlanText, contains('idx_message_search_group_time'));
      expect(searchPlanText, isNot(contains('SCAN m')));
    });
  });
}
