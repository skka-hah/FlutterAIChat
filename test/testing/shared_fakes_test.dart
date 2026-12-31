@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'testing.dart';

void main() {
  group('FakeBaseLLM', () {
    test('dequeues decisions, emits stream events, and records calls',
        () async {
      final llm = FakeBaseLLM(modelName: 'test-model');
      final streamed = <StreamingMessageEvent>[];

      llm.enqueueDecision(
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'first',
          providerState: {},
          isTerminal: true,
        ),
        streamEvents: const [
          StreamingMessageStopEvent(messageId: 'm-1'),
        ],
      );
      llm.enqueueDecisionError(StateError('boom'));

      final first = await llm.planTurnDecision(
        carriers: const [SyntheticCarrier.user('hello')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: true,
        config: ChatConfig(
          systemPrompt: 'sys',
          onPlannerRuntimeStream: streamed.add,
        ),
        availableTools: const [
          PlannerToolOption(
            name: 'Read',
            description: 'read file',
            inputSchema: {'type': 'object'},
          ),
        ],
      );

      expect(first?.assistantMessage, 'first');
      expect(streamed, hasLength(1));
      expect(llm.planDecisionCalls, hasLength(1));
      expect(llm.lastPlanCall!.availableTools.single.name, 'Read');
      expect(llm.getModelName(ChatConfig(systemPrompt: '')), 'test-model');

      await expectLater(
        () => llm.planTurnDecision(
          carriers: const [],
          activeApiStyle: ChatTurnProviderStyle.openaiResponses,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(isA<StateError>()),
      );
      expect(llm.planDecisionCalls, hasLength(2));
    });

    test('supports custom async handlers, summaries, and webpage processing',
        () async {
      final gate = Completer<void>();
      final llm = FakeBaseLLM(defaultSummary: 'fallback summary');
      llm.enqueueDecisionHandler((call) async {
        await gate.future;
        return const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'delayed',
          providerState: {},
          isTerminal: true,
        );
      });
      llm.enqueueSummary('queued summary');
      llm.enqueueWebpageResult('extracted text');

      final pending = llm.planTurnDecision(
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: true,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );
      gate.complete();
      final decision = await pending;
      expect(decision?.assistantMessage, 'delayed');

      final summary1 = await llm.summarizeConversation([
        ChatMessage(text: 'hi', role: MessageRole.user),
      ]);
      final summary2 = await llm.summarizeConversationWithConfig(
        [ChatMessage(text: 'next', role: MessageRole.user)],
        config: ChatConfig(systemPrompt: 'side'),
      );
      expect(summary1, 'queued summary');
      expect(summary2, 'fallback summary');
      expect(llm.summarizeCalls, hasLength(2));
      expect(llm.lastSummarizeCall!.config?.systemPrompt, 'side');

      final page = await llm.processWebpageContent(
        webpageContent: '<html>body</html>',
        prompt: 'summarize',
      );
      expect(page, 'extracted text');
      expect(llm.webpageCalls.single.prompt, 'summarize');
    });
  });

  group('FakeChatStorage', () {
    test('persists groups, messages, attachments, and pagination in memory',
        () async {
      final storage = FakeChatStorage();
      final groupId = await storage.insertGroup(ChatGroup(title: 'Chat 1'));

      final t0 = DateTime(2026, 6, 1, 10, 0);
      final m1 = await storage.insertMessage(
        ChatMessage(text: 'one', role: MessageRole.user, timestamp: t0),
        groupId,
      );
      await storage.insertMessageAttachments(m1, [
        ChatAttachment.image(
          localId: 'img-1',
          fileName: 'photo.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready,
        ),
      ]);
      await storage.insertMessage(
        ChatMessage(
          text: 'two',
          role: MessageRole.assistant,
          timestamp: t0.add(const Duration(minutes: 1)),
        ),
        groupId,
      );
      final m3 = await storage.insertMessage(
        ChatMessage(
          text: 'three',
          role: MessageRole.user,
          timestamp: t0.add(const Duration(minutes: 2)),
        ),
        groupId,
      );

      expect(await storage.getGroupMessageCount(groupId), 3);
      final latestPage = await storage.getMessagesByGroupWithPagination(
        groupId: groupId,
        limit: 2,
        offset: 0,
      );
      expect(latestPage.map((m) => m.text).toList(), ['two', 'three']);

      final olderPage = await storage.getMessagesByGroupWithPagination(
        groupId: groupId,
        limit: 2,
        offset: 2,
      );
      expect(olderPage.single.text, 'one');
      expect(olderPage.single.attachments, hasLength(1));

      await storage.updateMessage(m3, 'three-edited');
      await storage.updateMessageReasoning(m3, 'thought');
      await storage.updateStructuredMessage(
        m3,
        text: 'three-structured',
        status: MessageStatus.completed,
        contentType: MessageContentType.plainText,
        payloadJson: jsonEncode({'k': 'v'}),
      );
      final all = await storage.getMessagesByGroup(groupId);
      expect(all.last.text, 'three-structured');
      expect(all.last.payloadJson?['k'], 'v');

      final search =
          await storage.messagesForSearch(groupId, beforeMessageId: m3).toList();
      expect(search.map((m) => m.text).toList(), ['two', 'one']);
    });

    test('persists turns, steps, events, artifacts, runtime configs, and fails on demand',
        () async {
      final storage = FakeChatStorage();
      final groupId = await storage.insertGroup(ChatGroup(title: 'Ops'));
      final turnId = await storage.insertTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'run',
        ),
      );
      final stepId = await storage.insertTurnStep(
        ChatTurnStep(
          turnId: turnId,
          stepIndex: 0,
          toolName: 'Read',
          toolArgsJson: const {'path': '/a.txt'},
          status: ChatTurnStepStatus.planned,
        ),
      );
      expect((await storage.getTurnStep(stepId))?.toolName, 'Read');

      final seq1 = await storage.getNextEventSequence(turnId);
      await storage.insertEvent(
        ChatEvent(
          turnId: turnId,
          groupId: groupId,
          sequence: seq1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'run',
        ),
      );
      expect(await storage.getNextEventSequence(turnId), 2);

      await storage.insertOrReplaceArtifactRecord(
        ArtifactRecord(
          artifactId: 'art-1',
          groupId: groupId,
          title: 'Chart',
          type: ArtifactType.html,
          sourcePath: '/workspaces/.default/chart.html',
          originTurnId: turnId,
          createdAt: DateTime(2026, 6, 1),
          lastUpdatedAt: DateTime(2026, 6, 1),
        ),
      );
      expect(
        (await storage.getArtifactRecord(
          groupId: groupId,
          artifactId: 'art-1',
        ))
            ?.title,
        'Chart',
      );

      await storage.insertSessionRuntimeConfig(
        SessionRuntimeConfig(
          groupId: groupId,
          providerId: 'p1',
          modelId: 'm1',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
        ),
      );
      expect(
        (await storage.getSessionRuntimeConfigByGroup(groupId))?.modelId,
        'm1',
      );

      storage.failOperationOnce('updateGroupTitle', StateError('transient'));
      await expectLater(
        () => storage.updateGroupTitle(groupId, 'Should fail once'),
        throwsA(isA<StateError>()),
      );
      await storage.updateGroupTitle(groupId, 'Renamed');
      expect((await storage.getGroupById(groupId))?.title, 'Renamed');

      storage.failOperation('deleteGroup', StateError('locked'));
      await expectLater(
        () => storage.deleteGroup(groupId),
        throwsA(isA<StateError>()),
      );
      storage.clearErrors();
      await storage.deleteGroup(groupId);
      expect(await storage.getGroupById(groupId), isNull);
    });
  });

  group('FakeHttpClient', () {
    test('serves queued JSON responses, errors, and records requests',
        () async {
      final client = FakeHttpClient()
        ..enqueueJson({'ok': true}, statusCode: 201)
        ..enqueueError(Exception('network down'));

      final response = await client.post(
        Uri.parse('https://example.com/v1/test'),
        headers: {'Authorization': 'Bearer token'},
        body: jsonEncode({'hello': 'world'}),
      );

      expect(response.statusCode, 201);
      expect(jsonDecode(response.body), {'ok': true});
      expect(client.recordedRequests, hasLength(1));
      expect(
        client.recordedRequests.single.headers['Authorization'],
        'Bearer token',
      );

      await expectLater(
        () => client.get(Uri.parse('https://example.com/fail')),
        throwsA(isA<Exception>()),
      );

      client.close();
      expect(client.isClosed, isTrue);
    });

    test('supports handler callback fallback', () async {
      final client = FakeHttpClient(
        handler: (request) async => http.Response('echo:${request.url.path}', 200),
      );

      final response = await client.get(Uri.parse('https://example.com/ping'));
      expect(response.body, 'echo:/ping');
    });
  });

  group('Fake repositories', () {
    test('FakeChatEventRepository and FakeChatTurnRepository share storage',
        () async {
      final storage = FakeChatStorage();
      final turnRepo = FakeChatTurnRepository(storage: storage);
      final eventRepo = FakeChatEventRepository(storage: storage);

      final turnId = await turnRepo.createTurn(
        ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: 'hello',
        ),
      );
      await eventRepo.appendUserMessage(
        turnId: turnId,
        groupId: 1,
        content: 'hello',
      );
      await turnRepo.markCompleted(turnId, finalResponseText: 'done');

      expect(eventRepo.recordedEvents, hasLength(1));
      expect(eventRepo.recordedEvents.single.sequence, 1);
      expect((await turnRepo.getTurn(turnId))?.status, ChatTurnStatus.completed);
    });

    test('FakeAppSettingsRepository stores providers, policies, and preferences',
        () async {
      final repo = FakeAppSettingsRepository(
        providers: const [
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'sk-test',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
            ],
          ),
        ],
      );

      final llmConfig = await repo.getLlmConfig();
      expect(llmConfig.model, 'gpt-5.4');
      expect(llmConfig.apiKey, 'sk-test');

      await repo.addTrustedToolName('Read');
      expect(await repo.getTrustedToolNames(), contains('Read'));

      await repo.saveThemeId('claude');
      expect(repo.getThemeIdSync(), 'claude');

      await repo.saveMemoryAccess(recall: true, save: true);
      expect(repo.useSavedMemory, isTrue);
      expect(repo.saveMemoryAutomatically, isTrue);
      await repo.saveMemoryAccess(recall: false);
      expect(repo.memoryRevocations.recall, 1);
    });
  });
}
