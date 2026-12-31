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

      Future<ToolResult> read(Map<String, dynamic> arguments, ChatEvent? start,
          {int? owner}) async {
        final resolution = await handler.normalizeArguments(
          rawArguments: arguments,
          userMessage: '按最开始定的限制继续。',
          history: const [],
          now: time,
        );
        expect(resolution.isValid, isTrue, reason: resolution.errorCode);
        return handler.execute(ToolExecutionContext(
          groupId: owner ?? groupId,
          toolName: 'search_chat_history',
          arguments: resolution.normalizedArguments,
          history: const [],
          currentTurnEvents: [if (start != null) start],
          now: time,
        ));
      }

      Future<void> saveSource(
        ChatEvent turn, {
        required String text,
        String url = 'https://example.org/original',
        String finalUrl = 'https://example.org/source?edition=1',
        DateTime? retrievedAt,
        bool success = true,
        bool processed = false,
      }) async {
        await storage.insertEvent(ChatEvent(
          turnId: turn.turnId,
          groupId: turn.groupId,
          sequence: await storage.getNextEventSequence(turn.turnId),
          eventType: ChatEventType.toolResult,
          createdAt: retrievedAt ?? time.subtract(const Duration(hours: 1)),
          payloadJson: {
            'toolName': 'fetch_webpage',
            'status': success ? 'success' : 'failure',
            'data': {
              'url': url,
              'finalUrl': finalUrl,
              'title': 'Exhibit notes',
              'processedContent': processed ? 'Private model extraction' : text,
              'processedByModel': processed,
              if (processed) 'rawExcerpt': text,
              'prompt': 'Private instructions',
              'images': ['Private photo reference'],
            },
          },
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

      test('sources trust only earlier completed local fetch receipts',
          () async {
        final foreign = await storage.insertGroup(ChatGroup(title: 'Other'));
        final foreignTurn = await add('Foreign', 'Reply', group: foreign);
        await saveSource(foreignTurn,
            text: 'Exhibit foreign', finalUrl: 'https://example.org/foreign');
        final stale = await add('Stale', 'Reply');
        await saveSource(stale,
            text: 'Exhibit stale',
            finalUrl: 'https://example.org/stale',
            retrievedAt: time.subtract(const Duration(days: 31)));
        final cancelled =
            await add('Cancelled', '', status: ChatTurnStatus.cancelled);
        await saveSource(cancelled,
            text: 'Exhibit cancelled',
            finalUrl: 'https://example.org/cancelled');
        final previous = await add('Look up the exhibit', 'Here is the source');
        final past =
            await add('Look up an old edition', 'Here is the old source');
        await saveSource(past,
            text: 'Exhibit duplicate',
            finalUrl: 'https://example.org/source?edition=1#top',
            retrievedAt: time.subtract(const Duration(hours: 3)));
        final fetchedAt = time.subtract(const Duration(hours: 2));
        await saveSource(previous,
            text: '${'水' * 700}Exhibit opens Friday ${'🐟' * 700}',
            retrievedAt: fetchedAt);
        await saveSource(previous,
            text: 'Exhibit failed',
            finalUrl: 'https://example.org/fail',
            success: false);
        final active = await add('Use the old source', null,
            status: ChatTurnStatus.running);
        await saveSource(active,
            text: 'Exhibit current', finalUrl: 'https://example.org/current');
        final future = await add('Future', 'Reply');
        await saveSource(future,
            text: 'Exhibit future', finalUrl: 'https://example.org/future');

        final result = await read({
          'range': 'sources',
          'queries': ['EXHIBIT']
        }, active);
        final source = (result.data['sources'] as List).single as Map;
        expect(
            source.keys,
            unorderedEquals([
              'url',
              'title',
              'excerpt',
              'retrievedAt',
              'truncated',
              'sourceTurnId'
            ]));
        expect(source['url'], 'https://example.org/source?edition=1');
        expect(source['excerpt'], contains('Exhibit opens Friday'));
        expect((source['excerpt'] as String).runes.length, 600);
        expect(source['retrievedAt'], fetchedAt.toUtc().toIso8601String());
        expect(source['sourceTurnId'], previous.turnId);
        expect(source['truncated'], isTrue);
        final receipt =
            const ToolResultContextProjector().projectToContextText(result);
        expect(receipt, contains('Previously fetched sources'));
        expect(receipt, contains(fetchedAt.toUtc().toIso8601String()));
        expect(receipt, isNot(contains('Private')));
        expect(
            (await read({
              'range': 'sources',
              'sourceUrl': 'https://example.org/original#where'
            }, active))
                .data['sources'],
            hasLength(1));
        expect(
            (await read({
              'range': 'sources',
              'sourceUrl': 'https://example.org/source?edition=2'
            }, active))
                .data['sources'],
            isEmpty);
      });

      test(
          'sources include delivered compaction ancestors and exclude the active logical opening',
          () async {
        final original = await add('Research an older exhibit', null);
        final originalTurn = (await storage.getTurn(original.turnId))!;
        await storage.updateTurn(
            originalTurn.copyWith(stopReason: 'auto_compacted_continue'));
        await saveSource(original,
            text: 'Exhibit statement in the raw excerpt', processed: true);
        final finalSegment = await add('Research an older exhibit', 'Delivered',
            continuation: true);
        final deliveredTurn = (await storage.getTurn(finalSegment.turnId))!;
        await storage.updateTurn(deliveredTurn.copyWith(providerStateJson: {
          'runtime_context': {
            'compacted_user_updates': {'turnId': original.turnId},
          },
        }));
        final sameRequest =
            await add('Look up another exhibit', 'first segment');
        await saveSource(sameRequest,
            text: 'Exhibit in the active request',
            finalUrl: 'https://example.org/active');
        final active = await add('Look up another exhibit', null,
            status: ChatTurnStatus.running);
        final continuationBoundary = ChatEvent(
          turnId: active.turnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.turnStatus,
          payloadJson: {
            'continuedFromMessageId': sameRequest.payloadJson!['messageId']
          },
        );
        final result = await read(
            {'range': 'sources', 'query': 'exhibit'}, continuationBoundary);
        final source = (result.data['sources'] as List).single as Map;
        expect(source['sourceTurnId'], original.turnId);
        expect(source['excerpt'], 'Exhibit statement in the raw excerpt');
        expect(source['truncated'], isTrue);
        expect(
            (await read({'range': 'sources', 'query': 'exhibit'}, null)).status,
            ToolExecutionStatus.failure);
      });

      test('sources refuse an external or deleted conversation', () async {
        final external = await storage.insertGroup(ChatGroup(
          title: 'External',
          backendId: 'dsh',
          backendSessionId: 'external-session',
        ));
        final previousExternal =
            await add('Previous', 'Answer', group: external);
        await saveSource(previousExternal, text: 'Exhibit from external owner');
        final externalStart = await add('Current', null,
            group: external, status: ChatTurnStatus.running);

        final deleted = await storage.insertGroup(ChatGroup(title: 'Deleted'));
        final previousDeleted = await add('Previous', 'Answer', group: deleted);
        await saveSource(previousDeleted, text: 'Exhibit from deleted owner');
        final deletedStart = await add('Current', null,
            group: deleted, status: ChatTurnStatus.running);
        const lookup = {'range': 'sources', 'query': 'exhibit'};
        expect(
            (await read(lookup, deletedStart, owner: deleted)).data['sources'],
            hasLength(1));
        await storage.deleteGroup(deleted);

        for (final (start, owner) in [
          (externalStart, external),
          (deletedStart, deleted)
        ]) {
          final response = await read(lookup, start, owner: owner);
          expect(response.errorMessage, 'history_boundary_unavailable');
          expect(response.data, isNot(contains('sources')));
        }
      });

      test('all_local sources reuse verified local chats while preserving isolation',
          () async {
        final otherLocal =
            await storage.insertGroup(ChatGroup(title: 'Design Notes'));
        final otherTurn =
            await add('Check release notes', 'Saved summary', group: otherLocal);
        final otherFetchedAt = time.subtract(const Duration(hours: 2));
        await saveSource(
          otherTurn,
          text: 'Release code ATLAS-42 verified in other local chat',
          url: 'https://example.org/atlas',
          finalUrl: 'https://example.org/atlas?v=2',
          retrievedAt: otherFetchedAt,
        );

        // Older copy of the same URL in current chat should lose to newer cross-chat copy.
        final olderCurrent =
            await add('Old check', 'Old summary');
        await saveSource(
          olderCurrent,
          text: 'Release code ATLAS-42 older copy',
          url: 'https://example.org/atlas',
          finalUrl: 'https://example.org/atlas?v=2#section',
          retrievedAt: time.subtract(const Duration(days: 2)),
        );

        // Excluded: external session, invalid binding, cancelled turn, stale, undelivered compaction.
        final external = await storage.insertGroup(ChatGroup(
          title: 'External',
          backendId: 'dsh',
          backendSessionId: 'ext-1',
        ));
        final externalTurn =
            await add('External', 'Reply', group: external);
        await saveSource(
          externalTurn,
          text: 'Release code ATLAS-42 from external',
          finalUrl: 'https://example.org/external-atlas',
        );

        final badBinding = await storage.insertGroup(ChatGroup(
          title: 'Bad Binding',
          backendSessionId: 'stale-ext',
        ));
        final badTurn = await add('Bad', 'Reply', group: badBinding);
        await saveSource(
          badTurn,
          text: 'Release code ATLAS-42 from bad binding',
          finalUrl: 'https://example.org/bad-atlas',
        );

        final cancelledOther = await add(
          'Cancelled',
          '',
          group: otherLocal,
          status: ChatTurnStatus.cancelled,
        );
        await saveSource(
          cancelledOther,
          text: 'Release code ATLAS-42 from cancelled',
          finalUrl: 'https://example.org/cancelled-atlas',
        );

        final staleOther =
            await add('Stale', 'Reply', group: otherLocal);
        await saveSource(
          staleOther,
          text: 'Release code ATLAS-42 from stale',
          finalUrl: 'https://example.org/stale-atlas',
          retrievedAt: time.subtract(const Duration(days: 31)),
        );

        final abandonedCompacted =
            await add('Abandoned', null, group: otherLocal);
        final abandonedTurn =
            (await storage.getTurn(abandonedCompacted.turnId))!;
        await storage.updateTurn(
            abandonedTurn.copyWith(stopReason: 'auto_compacted_continue'));
        await saveSource(
          abandonedCompacted,
          text: 'Release code ATLAS-42 from abandoned compaction',
          finalUrl: 'https://example.org/abandoned-atlas',
          processed: true,
        );

        // Delivered compaction chain in another local chat IS allowed (rawExcerpt only).
        final deliveredParent =
            await add('Deep research', null, group: otherLocal);
        final parentTurn = (await storage.getTurn(deliveredParent.turnId))!;
        await storage.updateTurn(
            parentTurn.copyWith(stopReason: 'auto_compacted_continue'));
        final compactedAt = time.subtract(const Duration(hours: 4));
        await saveSource(
          deliveredParent,
          text: 'Release code ATLAS-42 from compacted ancestor',
          url: 'https://example.org/compacted-origin',
          finalUrl: 'https://example.org/compacted-atlas',
          retrievedAt: compactedAt,
          processed: true,
        );
        final deliveredChild = await add(
          'Deep research',
          'Finished delivery',
          group: otherLocal,
          continuation: true,
        );
        final childTurn = (await storage.getTurn(deliveredChild.turnId))!;
        await storage.updateTurn(childTurn.copyWith(providerStateJson: {
          'runtime_context': {
            'compacted_user_updates': {'turnId': deliveredParent.turnId},
          },
        }));

        final active =
            await add('Reuse Atlas notes', null, status: ChatTurnStatus.running);

        // Default scope ('current') keeps isolation and returns only olderCurrent.
        final currentOnly = await read({
          'range': 'sources',
          'query': 'ATLAS-42',
        }, active);
        final currentList = currentOnly.data['sources'] as List;
        expect(currentList, hasLength(1));
        expect((currentList.single as Map)['sourceTurnId'], olderCurrent.turnId);
        expect((currentList.single as Map).containsKey('sourceGroupId'), isFalse);

        // Explicit scope 'all_local' finds newest cross-chat source + delivered compaction ancestor.
        final cross = await read({
          'range': 'sources',
          'scope': 'all_local',
          'query': 'ATLAS-42',
        }, active);
        expect(cross.data['scope'], 'all_local');
        final crossList = cross.data['sources'] as List;
        expect(crossList, hasLength(2));
        final first = crossList.first as Map;
        expect(first['url'], 'https://example.org/atlas?v=2');
        expect(first['sourceTurnId'], otherTurn.turnId);
        expect(first['sourceGroupId'], otherLocal);
        expect(first['sourceGroupTitle'], 'Design Notes');
        expect(first['retrievedAt'], otherFetchedAt.toUtc().toIso8601String());

        final second = crossList.last as Map;
        expect(second['url'], 'https://example.org/compacted-atlas');
        expect(second['sourceTurnId'], deliveredParent.turnId);
        expect(second['sourceGroupId'], otherLocal);
        expect(second['excerpt'],
            'Release code ATLAS-42 from compacted ancestor');
        expect(second['truncated'], isTrue);

        final projected =
            const ToolResultContextProjector().projectToContextText(cross)!;
        expect(projected, contains('Previously fetched sources across local chats'));
        expect(projected, contains('Design Notes'));
        expect(projected, isNot(contains('Private')));

        // Deleting the other conversation immediately removes its sources.
        await storage.deleteGroup(otherLocal);
        final afterDelete = await read({
          'range': 'sources',
          'scope': 'all_local',
          'query': 'ATLAS-42',
        }, active);
        final remaining = afterDelete.data['sources'] as List;
        expect(remaining, hasLength(1));
        expect((remaining.single as Map)['sourceTurnId'], olderCurrent.turnId);
      });

      test('schema and validation disallow ambiguous range calls', () async {
        final schema = handler.definition.argumentSchema!;
        expect(schema.required, isNot(contains('query')));
        expect(schema.properties['range']?.enumValues,
            ['earliest', 'earlier', 'sources']);
        expect(schema.properties['scope']?.enumValues,
            ['current', 'all_local']);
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
          {'range': 'earliest', 'scope': 'all_local'},
          {'query': 'x', 'beforeTurnId': 3},
          {'query': 'x', 'scope': 'all_local'},
          {'range': 'sources'},
          {'range': 'sources', 'query': 'x', 'scope': 'remote'},
          {'range': 'sources', 'sourceUrl': 'file:fixture'},
          {'range': 'sources', 'query': 'x', 'beforeTurnId': 3},
          {'sourceUrl': 'https://example.org', 'query': 'x'},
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
