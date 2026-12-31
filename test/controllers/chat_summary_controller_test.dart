@Tags(['unit'])
library;

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

void main() {
  group('DefaultChatSummaryController.isDefaultTitle', () {
    test('matches auto-generated defaults: 新对话 <digits>', () {
      expect(DefaultChatSummaryController.isDefaultTitle('新对话 1'), isTrue);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话 42'), isTrue);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话 9999'), isTrue);
    });

    test('matches legacy defaults: AI Chat / 默认对话', () {
      expect(DefaultChatSummaryController.isDefaultTitle('AI Chat'), isTrue);
      expect(DefaultChatSummaryController.isDefaultTitle('默认对话'), isTrue);
    });

    test('rejects user-customized titles starting with 新对话', () {
      expect(DefaultChatSummaryController.isDefaultTitle('新对话的想法'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话abc'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话1'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('新对话 1 备注'), isFalse);
    });

    test('rejects unrelated titles', () {
      expect(DefaultChatSummaryController.isDefaultTitle(''), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('今天的工作'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('ai chat'), isFalse);
      expect(DefaultChatSummaryController.isDefaultTitle('默认对话 1'), isFalse);
    });
  });

  testWidgets('background summary timer renames only the originating group',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = FakeChatStorage();
    final llm = FakeBaseLLM(
      modelName: 'summary-test',
      defaultSummary: 'session-summary',
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
        appSettingsRepositoryProvider.overrideWithValue(AppSettingsRepository(
          await SharedPreferences.getInstance(),
          localDefaultsLoader: () async => null,
        )),
        chatServiceProvider.overrideWithValue(ChatService(llm: llm)),
      ],
    );
    addTearDown(container.dispose);

    final first = await storage.insertGroup(ChatGroup(title: '新对话 1'));
    final second = await storage.insertGroup(ChatGroup(title: '新对话 2'));
    final summary = container.read(chatSummaryControllerProvider);
    final selection = container.read(currentGroupProvider.notifier);
    for (final id in [first, second]) {
      selection.state = storage.groups[id]!;
      container.read(selectedMessagesNotifierProvider).setMessages([
        for (var i = 0; i < 6; i++)
          ChatMessage(
            text: 'group-$id-message-$i',
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            status: MessageStatus.completed,
          ),
      ]);
      summary.scheduleAutoSummary();
      await tester.pump(const Duration(seconds: 10));
    }

    List<String> summarizedMessages() => llm.summarizeCalls
        .expand((call) => call.messages.map((message) => message.text))
        .toList();

    expect(summarizedMessages(), isEmpty);
    await tester.pump(const Duration(seconds: 11));
    expect(summarizedMessages(), hasLength(6));
    expect(summarizedMessages(), everyElement(startsWith('group-$first-')));
    expect(storage.groups[first]!.title, 'session-summary');
    expect(storage.groups[second]!.title, '新对话 2');
    expect(selection.state?.id, second);
    expect(selection.state?.title, '新对话 2');

    summary.cancelAutoSummaryTimer(groupId: second);
    await tester.pump(const Duration(seconds: 30));
    expect(storage.groups[second]!.title, '新对话 2');
    expect(summarizedMessages(), hasLength(6));
  });

  test('summarizeAndUpdateTitle uses current session runtime override',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'global-provider',
        defaultModelId: 'global-model',
        providers: [
          LlmProviderConfig(
            id: 'global-provider',
            name: 'Global',
            apiKey: 'global-key',
            baseUrl: 'https://global.example/v1/chat/completions',
            apiStyle: ApiStyle.chatCompletions,
            models: [
              LlmProviderModel(id: 'global-model', name: 'global-model'),
            ],
          ),
          LlmProviderConfig(
            id: 'session-provider',
            name: 'Session',
            apiKey: 'session-key',
            baseUrl: 'https://session.example/v1/chat/completions',
            apiStyle: ApiStyle.chatCompletions,
            models: [
              LlmProviderModel(id: 'session-model', name: 'session-model'),
            ],
          ),
          LlmProviderConfig(
            id: 'side-provider',
            name: 'Side',
            apiKey: 'side-key',
            baseUrl: 'https://side.example/v1/messages',
            apiStyle: ApiStyle.anthropicMessages,
            models: [
              LlmProviderModel(id: 'side-model', name: 'side-model'),
            ],
          ),
        ],
      ),
    );
    final llm = FakeBaseLLM(
      modelName: 'summary-test',
      defaultSummary: 'session-summary',
    );
    final storage = FakeChatStorage();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
        appSettingsRepositoryProvider.overrideWithValue(repository),
        chatServiceProvider.overrideWithValue(ChatService(llm: llm)),
      ],
    );
    addTearDown(container.dispose);

    final groupId = await storage.insertGroup(ChatGroup(title: '新对话 1'));
    container.read(currentGroupProvider.notifier).state =
        storage.groups[groupId]!;
    container.read(selectedMessagesNotifierProvider).setMessages([
      for (var i = 0; i < 6; i += 1)
        ChatMessage(
          text: 'message-$i',
          role: i.isEven ? MessageRole.user : MessageRole.assistant,
          status: MessageStatus.completed,
        ),
    ]);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      groupId: groupId,
      providerId: 'session-provider',
      modelId: 'session-model',
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      sideProviderId: 'side-provider',
      sideModelId: 'side-model',
      sideProviderStyle: ChatTurnProviderStyle.anthropicMessages,
    );

    final summary = await container
        .read(chatSummaryControllerProvider)
        .summarizeAndUpdateTitle();

    expect(summary, 'session-summary');
    final capturedConfig = llm.lastSummarizeCall?.config;
    expect(capturedConfig, isNotNull);
    expect(
      capturedConfig!.sideRuntimeConfigOverride?.apiUrl,
      'https://side.example/v1/messages',
    );
    expect(
      capturedConfig.sideRuntimeConfigOverride?.model,
      'side-model',
    );
  });
}
