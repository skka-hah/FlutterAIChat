import 'dart:convert';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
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
    group(web ? 'Web history ranges' : 'SQLite history ranges', () {
      late ChatStorage storage;
      late ToolHandler handler;
      late int groupId;
      final time = DateTime(2026, 5, 1);

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          storage = WebChatStorage(await SharedPreferences.getInstance());
        } else {
          final helper = DatabaseHelper(
            databaseName: 'range-${DateTime.now().microsecondsSinceEpoch}.db',
          );
          final db = await helper.database;
          addTearDown(() async {
            await db.close();
            await databaseFactory.deleteDatabase(db.path);
          });
          storage = helper;
        }
        groupId = await storage.insertGroup(ChatGroup(title: 'Primary'));
        handler = buildDefaultToolRuntimeRegistry(
          toolExecutor: ToolExecutor(chatStorage: storage),
        ).findHandler('search_chat_history')!;
      });

      Future<ChatEvent> add(
        String question,
        String? answer, {
        int? group,
        ChatTurnStatus status = ChatTurnStatus.completed,
        bool continuation = false,
      }) async {
        final owner = group ?? groupId;
        final messageId = await storage.insertMessage(
            ChatMessage(
              text: question,
              role: MessageRole.user,
              status: MessageStatus.completed,
              timestamp: time,
            ),
            owner);
        final id = await storage.insertTurn(ChatTurn(
          groupId: owner,
          status: status,
          userInput: question,
          finalResponseText: answer,
          createdAt: time,
          providerStateJson: const {'debug': 'private provider data'},
        ));
        final events = ChatEventRepository(storage);
        final start = continuation
            ? await events.appendTurnStatus(
                turnId: id,
                groupId: owner,
                content: 'continue',
                continuedFromMessageId: messageId)
            : await events.appendUserMessage(
                turnId: id,
                groupId: owner,
                content: question,
                extraPayloadJson: {'messageId': messageId});
        await events.appendToolResult(
          turnId: id,
          groupId: owner,
          content: 'private tool result',
        );
        if (answer != null) {
          await storage.insertMessage(
              ChatMessage(
                role: MessageRole.assistant,
                text: answer,
                timestamp: time,
                status: status == ChatTurnStatus.completed
                    ? MessageStatus.completed
                    : MessageStatus.failed,
                reasoningContent: 'private reasoning',
                payloadJson: {'agentTurnId': id, 'isFinalAnswer': true},
              ),
              owner);
        }
        return start;
      }

      Future<ToolResult> read(
          Map<String, dynamic> arguments, ChatEvent? start) async {
        final resolution = await handler.normalizeArguments(
          rawArguments: arguments,
          userMessage: '按最开始定的限制继续。',
          history: const [],
          now: time,
        );
        expect(resolution.isValid, isTrue, reason: resolution.errorCode);
        return handler.execute(ToolExecutionContext(
          groupId: groupId,
          toolName: 'search_chat_history',
          arguments: resolution.normalizedArguments,
          history: const [],
          currentTurnEvents: [if (start != null) start],
          now: time,
        ));
      }

      test('earliest pairs only past completed text, including continuations',
          () async {
        final foreign = await storage.insertGroup(ChatGroup(title: 'Other'));
        await add('private question', 'private answer', group: foreign);
        for (final status in ChatTurnStatus.values
            .where((s) => s != ChatTurnStatus.completed)) {
          await add('private ${status.name}', 'private draft', status: status);
        }
        await add('private unanswered', null);
        await add('private no text', '  \t\n');
        await add('', 'private no question');
        final first = await add('准备展览 🐟', '只用本地材料');
        final second =
            await add('Then?', 'A second answer', continuation: true);
        final third = await add('Third', '🐟' * 600);
        await add('Fourth', 'private fourth');
        final active = await add('private current', null,
            status: ChatTurnStatus.running, continuation: true);
        await add('private future', 'private later');
        final result =
            await read({'range': 'earliest', 'maxResults': 80}, active);
        expect(result.status, ToolExecutionStatus.success);
        final rows = result.data['turns'] as List;
        expect(rows.map((e) => e['turnId']),
            [first.turnId, second.turnId, third.turnId]);
        expect(jsonEncode(result.data), isNot(contains('private')));
        final answer = rows.last['answer'] as String;
        expect(answer.length, lessThanOrEqualTo(242));
        expect(answer, endsWith('…'));
        expect(utf8.decode(utf8.encode(answer)), answer);
        final projection =
            const ToolResultContextProjector().projectToContextText(result)!;
        expect(projection, contains('准备展览 🐟'));
        expect(projection, contains('只用本地材料'));
        expect(projection, contains('A second answer'));
        expect(projection, contains('turnId: ${first.turnId}'));
        expect(projection, isNot(contains('private')));
      });

      test(
          'earlier returns the nearest strictly older pairs in chronological order',
          () async {
        final starts = <ChatEvent>[];
        for (var i = 1; i <= 9; i++) {
          starts.add(await add('Question $i', 'Answer $i'));
        }
        final other = await storage.insertGroup(ChatGroup(title: 'Other'));
        final foreign = await add('private', 'private', group: other);
        final active =
            await add('Current', null, status: ChatTurnStatus.running);
        final previous = await read({
          'range': 'earlier',
          'beforeTurnId': starts[6].turnId,
          'maxResults': 2,
        }, active);
        expect((previous.data['turns'] as List).map((e) => e['question']),
            ['Question 5', 'Question 6']);
        final empty = await read(
            {'range': 'earlier', 'beforeTurnId': starts.first.turnId}, active);
        expect(empty.data['turns'], isEmpty);
        expect(const ToolResultContextProjector().projectToContextText(empty),
            contains('empty'));
        for (final id in [foreign.turnId, active.turnId, active.turnId + 500]) {
          final response =
              await read({'range': 'earlier', 'beforeTurnId': id}, active);
          expect(response.data['turns'] ?? [], isEmpty);
        }
      });

      test('range requests use the same tool permission as a literal lookup',
          () async {
        SharedPreferences.setMockInitialValues({});
        final policy = ToolPolicyService(
            repository:
                AppSettingsRepository(await SharedPreferences.getInstance()));
        final runtime = ToolCallService(
          toolExecutor: ToolExecutor(chatStorage: storage),
          toolPolicyService: policy,
        );
        await add('Question', 'Answer');
        final active =
            await add('current', null, status: ChatTurnStatus.running);
        Future<ToolPreparationResult> invoke() => runtime.executeToolInvocation(
              groupId: groupId,
              invocation: const ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'range': 'earliest'},
                status: ToolInvocationStatus.running,
                summary: '',
                requiresConfirmation: false,
              ),
              currentTurnEvents: [active],
            );
        await policy.blockTool('search_chat_history');
        final blocked = await invoke();
        expect(blocked.executionStarted, isFalse);
        expect(blocked.toolResult!.errorMessage, 'tool_blocked');
        expect(blocked.toolResult!.data, isNot(contains('turns')));
        await policy.unblockTool('search_chat_history');
        expect((await invoke()).toolResult!.data['turns'], hasLength(1));
      });

      test('cannot widen a trusted message boundary or read without one',
          () async {
        final old = await add('before', 'one');
        final excluded = await add('excluded', 'two');
        final current =
            await add('current', null, status: ChatTurnStatus.running);
        final boundary = ChatEvent(
          turnId: current.turnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.turnStatus,
          payloadJson: {
            'continuedFromMessageId': excluded.payloadJson!['messageId']
          },
        );
        final result = await read(
            {'range': 'earliest', 'beforeMessageId': 99999}, boundary);
        expect((result.data['turns'] as List).map((t) => t['turnId']),
            [old.turnId]);
        expect((await read({'range': 'earliest'}, null)).status,
            ToolExecutionStatus.failure);
      });

      test('schema and validation disallow ambiguous range calls', () async {
        final schema = handler.definition.argumentSchema!;
        expect(schema.required, isNot(contains('query')));
        expect(schema.properties['range']?.enumValues, ['earliest', 'earlier']);
        for (final locale in PromptLocale.values) {
          expect(schema.properties['range']!.resolveDescription(locale),
              contains('beforeTurnId'));
        }
        for (final args in <Map<String, dynamic>>[
          {},
          {'query': ''},
          {'range': 'other'},
          {'range': 'earlier'},
          {'range': 'earliest', 'query': 'old'},
          {'range': 'earliest', 'beforeTurnId': 3},
          {'query': 'x', 'beforeTurnId': 3},
          for (final id in [0, -1, 1.5, '4'])
            {'range': 'earlier', 'beforeTurnId': id},
        ]) {
          final result = await handler.normalizeArguments(
            rawArguments: args,
            userMessage: '',
            history: const [],
            now: time,
          );
          expect(result.isValid, isFalse, reason: args.toString());
        }
      });
    });
  }
}
