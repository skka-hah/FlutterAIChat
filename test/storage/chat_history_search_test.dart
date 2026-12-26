import 'dart:convert';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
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
          'finds a literal multilingual hit beyond the initial page and cursor buffer',
          () async {
        const term = r"Été 费用 %_[]'\.*🐬";
        final oldId = await storage.insertMessage(
            ChatMessage(
              text: '${"🐬" * 300}《$term》总计 120 元${"🐬" * 300}',
              role: MessageRole.assistant,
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
        for (var i = 0; i < 45; i++) {
          await storage.insertMessage(
              ChatMessage(
                text: 'Later reply $i',
                role: MessageRole.assistant,
                timestamp: DateTime(2026, 1, 1, 0, i),
              ),
              group);
        }
        final result = await executor.executeSearchChatHistory(
            groupId: group, query: '  ${term.toLowerCase()}  ');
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
        expect(page, hasLength(20));
        expect(page.last.text, 'Later reply 44');
        expect(page.first.text, 'Later reply 25');
      });

      test('keeps identical prior questions and excludes the current turn',
          () async {
        final timestamp = DateTime(2026);
        const question = '之前定了什么目标？';
        Future<int> write(String text, MessageRole role) =>
            storage.insertMessage(
                ChatMessage(text: text, role: role, timestamp: timestamp),
                group);
        final prior = await write(question, MessageRole.user);
        final answer = await write('目标是 10%', MessageRole.assistant);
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
            groupId: group, query: 'RESULT', maxResults: 90);
        expect(result.data['matchCount'], 10);
        expect((result.data['matches'] as List).first['text'], 'result 0');
        final absent =
            await executor.executeSearchChatHistory(groupId: group, query: '%');
        expect(absent.data['matches'], isEmpty);
      });
    });
  }
}
