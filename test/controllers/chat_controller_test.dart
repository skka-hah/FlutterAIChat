import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('chat providers expose dedicated controller and coordinator types', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(chatControllerProvider), isA<ChatController>());
    expect(
      container.read(chatSendCoordinatorProvider),
      isA<ChatSendCoordinator>(),
    );
    expect(
      container.read(chatSessionCoordinatorProvider),
      isA<ChatSessionCoordinator>(),
    );
  });

  test('controller initialization does not attach scroll listeners directly',
      () {
    final scrollController = _TrackingScrollController();
    final container = ProviderContainer(
      overrides: [
        scrollControllerProvider.overrideWith((ref) => scrollController),
        databaseProvider.overrideWithValue(_FakeChatStorage()),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: _NoopChatSendCoordinator(),
            sessionCoordinator: _NoopChatSessionCoordinator(),
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(() {
      scrollController.dispose();
      container.dispose();
    });

    container.read(chatControllerProvider);

    expect(scrollController.addListenerCalls, 0);
  });

  test(
      'cancelStreamSubscription resets send state and interrupts assistant message',
      () async {
    final subscription = _FakeStreamSubscription();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(_FakeChatStorage()),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: _NoopChatSendCoordinator(),
            sessionCoordinator: _NoopChatSessionCoordinator(),
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedChatSendNotifierProvider).update(
          phase: ChatSendPhase.streamingResponse,
          isGenerating: true,
        );
    container.read(streamSubscriptionProvider.notifier).state = subscription;
    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: 'partial answer',
        role: MessageRole.assistant,
        status: MessageStatus.generating,
      ),
    ]);

    container.read(chatControllerProvider).cancelStreamSubscription();

    expect(subscription.cancelled, isTrue);
    expect(container.read(streamSubscriptionProvider), isNull);
    expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
    expect(container.read(isGeneratingProvider), isFalse);
    expect(container.read(messagesProvider).single.status,
        MessageStatus.interrupted);
  });

  group('session owns its auto-summary timer', () {
    Future<void> runCase(
      int? cancelledGroup,
      Future<void> Function(ChatController controller) action,
    ) async {
      final summarySpy = _SpyChatSummaryController();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(_FakeChatStorage()),
          chatControllerProvider.overrideWith(
            (ref) => ChatController(
              ref,
              sendCoordinator: _NoopChatSendCoordinator(),
              sessionCoordinator: _NoopChatSessionCoordinator(),
              summaryController: summarySpy,
              preferencesController: _NoopChatPreferencesController(),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(chatControllerProvider);
      await action(controller);

      expect(
        summarySpy.cancelledGroups,
        cancelledGroup == null ? isEmpty : [cancelledGroup],
      );
    }

    test('loadCurrentGroup preserves pending summaries', () async {
      await runCase(null, (c) => c.loadCurrentGroup());
    });
    test('createNewGroup preserves pending summaries', () async {
      await runCase(null, (c) => c.createNewGroup());
    });
    test('deleteGroup cancels the deleted group summary', () async {
      await runCase(1, (c) => c.deleteGroup(1));
    });
    test('selectGroup preserves pending summaries', () async {
      final group = ChatGroup(id: 1, title: '新对话 1', systemPrompt: '');
      await runCase(null, (c) => c.selectGroup(group));
    });
  });

  Future<AppSettingsRepository> seededSettings() async {
    SharedPreferences.setMockInitialValues({});
    return AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'claude',
        defaultModelId: 'claude-sonnet',
        providers: [
          LlmProviderConfig(
            id: 'claude',
            name: 'Claude',
            apiKey: 'test-key',
            baseUrl: 'https://example.com/v1/messages',
            models: [
              LlmProviderModel(id: 'claude-sonnet', name: 'Claude Sonnet'),
            ],
          ),
        ],
      ),
    );
  }

  test('createNewGroup initializes draft runtime from seeded provider settings',
      () async {
    final settingsRepository = await seededSettings();
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        databaseProvider.overrideWithValue(_FakeChatStorage()),
      ],
    );
    addTearDown(container.dispose);

    await container.read(chatSessionCoordinatorProvider).createNewGroup();

    final runtime = container.read(currentSessionRuntimeConfigProvider);
    expect(runtime, isNotNull);
    expect(runtime!.providerId, 'claude');
    expect(runtime.modelId, 'claude-sonnet');
    expect(runtime.providerStyle, ChatTurnProviderStyle.anthropicMessages);
  });

  test('selectGroup restores persisted session runtime config', () async {
    SharedPreferences.setMockInitialValues({});
    final settingsRepository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'openai',
        defaultModelId: 'current-default',
        providers: [
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'current-default', name: 'Default'),
              LlmProviderModel(id: 'gpt-4.1', name: 'GPT-4.1'),
            ],
          ),
        ],
      ),
    );
    final storage = _FakeChatStorage(
      sessionRuntimeConfig: SessionRuntimeConfig(
        id: 5,
        groupId: 9,
        providerId: 'openai',
        modelId: 'gpt-4.1',
        providerStyle: ApiStyle.chatCompletions.toChatTurnProviderStyle(),
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(settingsRepository),
        databaseProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    await container.read(chatSessionCoordinatorProvider).selectGroup(
          ChatGroup(id: 9, title: 'persisted'),
        );

    final runtime = container.read(currentSessionRuntimeConfigProvider);
    expect(runtime, isNotNull);
    expect(runtime!.groupId, 9);
    expect(runtime.providerId, 'openai');
    expect(runtime.modelId, 'gpt-4.1');
    expect(runtime.providerStyle, ChatTurnProviderStyle.openaiChatCompletions);
  });

  test('startup reopens recent history and leaves stale days in a new draft',
      () async {
    final recent = ChatGroup(id: 9, title: 'recent');
    var latest = recent;
    final container = ProviderContainer(overrides: [
      appSettingsRepositoryProvider.overrideWithValue(await seededSettings()),
      databaseProvider.overrideWithValue(_FakeChatStorage(
        readLatestGroup: () async => latest,
        messagesByGroup: {
          9: [_testMessage(1, 'recent history')],
        },
      )),
    ]);
    addTearDown(container.dispose);
    final session = container.read(chatSessionCoordinatorProvider);
    await session.loadCurrentGroup();
    expect(container.read(currentGroupProvider)?.id, 9);
    expect(container.read(messagesProvider).single.text, 'recent history');

    latest = recent.copyWith(
      lastMessageAt: recent.lastMessageAt.subtract(const Duration(days: 2)),
    );
    await session.loadCurrentGroup();
    expect(container.read(currentGroupProvider)!.id, isNull);
    expect(container.read(messagesProvider), isEmpty);
  });

  test('opening history reads the latest page before loading older messages',
      () async {
    final storage = DatabaseHelper(
      databaseName: 'chat_paging_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    final group = ChatGroup(title: 'paged');
    final id = await storage.insertGroup(group);
    final time = DateTime(2026, 1, 1);
    final history = List.generate(137, (i) => 'message $i');
    for (final (i, text) in history.indexed) {
      await storage.insertMessage(
        ChatMessage(
          text: text,
          role: MessageRole.user,
          status: MessageStatus.completed,
          timestamp: time.add(Duration(seconds: i)),
        ),
        id,
      );
    }
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final session = container.read(chatSessionCoordinatorProvider);
    await session.selectGroup(group.copyWith(id: id));
    expect(container.read(messagesProvider).length, lessThan(history.length));
    var start = history.length;
    var end = history.length;
    while (start > 0) {
      final visible = container.read(visibleMessagesProvider);
      final first = history.indexOf(visible.first.text);
      expect(first, inInclusiveRange(0, start - 1));
      expect(first + visible.length, inInclusiveRange(start, end));
      expect(
          visible.map((m) => m.text), history.skip(first).take(visible.length));
      end = first + visible.length;
      start = first;
      final window = container.read(readingWindowProvider);
      expect(window?.hasOlder ?? container.read(hasMoreMessagesProvider),
          start > 0);
      if (start > 0) await session.loadMoreMessages();
    }
    // The earliest page can reach the live tail without retaining the whole
    // conversation or dropping a row as the far end is released.
    expect(container.read(visibleMessagesProvider).length,
        lessThan(history.length));
    while (end < history.length) {
      await session.loadMoreMessages(newer: true);
      final visible = container.read(visibleMessagesProvider);
      final first = history.indexOf(visible.first.text);
      expect(first, inInclusiveRange(start, end));
      expect(first + visible.length, greaterThan(end));
      expect(
          visible.map((m) => m.text), history.skip(first).take(visible.length));
      start = first;
      end = first + visible.length;
    }
    expect(container.read(readingWindowProvider), isNull);
    expect(container.read(messagesProvider).last.text, history.last);
  });

  test('loadMoreMessages prepends older page and clears exhausted pagination',
      () async {
    final storage = _FakeChatStorage(
      groupMessageCount: 3,
      paginatedMessages: [
        ChatMessage(
          id: 1,
          text: 'Older message',
          role: MessageRole.user,
          status: MessageStatus.completed,
          timestamp: DateTime(2026, 1, 1, 10),
        ),
      ],
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    container.read(currentGroupProvider.notifier).state = ChatGroup(
      id: 7,
      title: 'group',
    );
    container.read(hasMoreMessagesProvider.notifier).state = true;
    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 2,
        text: 'Newer message 1',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: DateTime(2026, 1, 1, 11),
      ),
      ChatMessage(
        id: 3,
        text: 'Newer message 2',
        role: MessageRole.user,
        status: MessageStatus.completed,
        timestamp: DateTime(2026, 1, 1, 12),
      ),
    ]);

    await container.read(chatSessionCoordinatorProvider).loadMoreMessages();

    expect(
      container.read(messagesProvider).map((message) => message.text).toList(),
      ['Older message', 'Newer message 1', 'Newer message 2'],
    );
    expect(container.read(hasMoreMessagesProvider), isFalse);
  });

  test('selectGroup clears stale messages before loading the next group',
      () async {
    final storage = _FakeChatStorage(
      messagesByGroup: {
        2: [
          ChatMessage(
            id: 2,
            text: 'Next group message',
            role: MessageRole.user,
            status: MessageStatus.completed,
            timestamp: DateTime(2026, 1, 1, 11),
          ),
        ],
      },
      groupMessageCount: 1,
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: 'Previous group message',
        role: MessageRole.user,
        status: MessageStatus.completed,
        timestamp: DateTime(2026, 1, 1, 10),
      ),
    ]);
    final selectFuture =
        container.read(chatSessionCoordinatorProvider).selectGroup(
              ChatGroup(
                id: 2,
                title: 'Next group',
              ),
            );

    expect(container.read(messagesProvider), isEmpty);

    await selectFuture;
    expect(
      container.read(messagesProvider).map((message) => message.text).toList(),
      ['Next group message'],
    );
  });

  test(
      'deleting the active chat keeps its editor alive during replacement lookup',
      () async {
    final lookup = Completer<ChatGroup?>();
    final started = Completer<void>();
    final storage = _FakeChatStorage(readLatestGroup: () {
      started.complete();
      return lookup.future;
    });
    final scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    final draft = scope.read(activeComposerDraftProvider);
    final deletion = scope.read(chatSessionCoordinatorProvider).deleteGroup(1);
    await started.future;
    draft.text.text = 'still mounted';
    final submission = draft.beginSubmission();
    draft.text.clear();
    lookup.complete(ChatGroup(id: 2, title: 'B'));
    await deletion;
    submission.restoreIfEmpty();
    expect(submission.isLatest, isFalse);
    expect(scope.read(currentGroupProvider)?.id, 2);
    expect(scope.read(textControllerProvider).text, isEmpty);
  });

  test('late runtime for A leaves selected group B configured', () async {
    final lateRuntime = Completer<SessionRuntimeConfig?>();
    final storage = _FakeChatStorage(
      sessionRuntimeConfig: _testRuntime(2),
      readRuntime: lateRuntime.future,
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(chatSessionCoordinatorProvider);

    final first = coordinator.selectGroup(ChatGroup(id: 1, title: 'A'));
    await coordinator.selectGroup(ChatGroup(id: 2, title: 'B'));
    lateRuntime.complete(_testRuntime(1));
    await first;

    expect(container.read(currentGroupProvider)?.id, 2);
    expect(container.read(currentSessionRuntimeConfigProvider)?.groupId, 2);
  });

  test('returning to A discards history from the first visit to A', () async {
    final firstRead = Completer<List<ChatMessage>>();
    final firstReadStarted = Completer<void>();
    final storage = _FakeChatStorage(
      messagesByGroup: {
        1: [_testMessage(3, 'new A')]
      },
      groupMessageCount: 1,
      readFirstHistory: () {
        firstReadStarted.complete();
        return firstRead.future;
      },
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(chatSessionCoordinatorProvider);
    final a = ChatGroup(id: 1, title: 'A');
    final first = coordinator.selectGroup(a);
    await firstReadStarted.future;
    await coordinator.selectGroup(ChatGroup(id: 2, title: 'B'));
    await coordinator.selectGroup(a);

    firstRead.complete([_testMessage(1, 'old A')]);
    await first;
    expect(container.read(messagesProvider).single.text, 'new A');
  });

  test('late pagination from A leaves B messages and pagination intact',
      () async {
    final aPage = Completer<List<ChatMessage>>();
    final bPage = Completer<List<ChatMessage>>();
    final aStarted = Completer<void>();
    final bStarted = Completer<void>();
    final storage = _FakeChatStorage(
      messagesByGroup: {
        2: [_testMessage(3, 'B')]
      },
      groupMessageCount: 2,
      readPage: (groupId) {
        if (groupId == 1) {
          aStarted.complete();
          return aPage.future;
        }
        bStarted.complete();
        return bPage.future;
      },
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    final coordinator = container.read(chatSessionCoordinatorProvider);
    await coordinator.selectGroup(ChatGroup(id: 1, title: 'A'));
    final first = coordinator.loadMoreMessages();
    await aStarted.future;
    await coordinator.selectGroup(ChatGroup(id: 2, title: 'B'));
    final second = coordinator.loadMoreMessages();
    await bStarted.future;

    aPage.complete([_testMessage(1, 'A')]);
    await first;
    expect(container.read(messagesProvider).single.text, 'B');
    expect(container.read(isLoadingMoreProvider), isTrue);

    bPage.complete([_testMessage(2, 'older B')]);
    await second;
    expect(container.read(messagesProvider).map((message) => message.text), [
      'older B',
      'B',
    ]);
    expect(container.read(isLoadingMoreProvider), isFalse);
  });

  test('database stores and loads message attachments', () async {
    final databaseHelper = DatabaseHelper(
      databaseName:
          'chat_attachment_test_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final groupId = await databaseHelper.insertGroup(
      ChatGroup(title: 'group'),
    );
    final message = ChatMessage(
      text: 'look at this image',
      role: MessageRole.user,
      status: MessageStatus.completed,
    );
    final messageId = await databaseHelper.insertMessage(message, groupId);
    final attachment = ChatAttachment.image(
      localId: 'att-1',
      fileName: 'demo.png',
      mimeType: 'image/png',
      byteSize: 128,
      localPath: '/tmp/demo.png',
      status: ChatAttachmentStatus.ready,
    );

    await databaseHelper.insertMessageAttachments(messageId, [attachment]);

    final loaded = await databaseHelper.getMessagesByGroup(groupId);
    expect(loaded.single.attachments, hasLength(1));
    expect(loaded.single.referenceJson?['attachments'], isNotNull);
    expect(
      (loaded.single.referenceJson?['attachments'] as List).single['fileName'],
      'demo.png',
    );
  });

  test('chat controller forwards send request with attachments', () async {
    final sendCoordinator = _RecordingChatSendCoordinator();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(_FakeChatStorage()),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: sendCoordinator,
            sessionCoordinator: _NoopChatSessionCoordinator(),
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final request = SendMessageRequest(
      text: '看下这张图',
      attachments: [
        ChatAttachment.image(
          localId: 'att-1',
          fileName: 'demo.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.selected,
        ),
      ],
    );

    await container.read(chatControllerProvider).sendMessageRequest(request);

    expect(sendCoordinator.lastRequest?.attachments, hasLength(1));
    expect(sendCoordinator.lastRequest?.text, '看下这张图');
    expect(
      sendCoordinator.lastRequest?.dispatchMode,
      SendMessageDispatchMode.steer,
    );
  });

  test('send message request defaults dispatch mode to steer', () {
    const request = SendMessageRequest(text: '继续');

    expect(request.dispatchMode, SendMessageDispatchMode.steer);
  });

  test('chat controller triggers manual compaction for current group',
      () async {
    final compactService = _SpySessionContextService();
    final sessionCoordinator = _RecordingChatSessionCoordinator();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(_FakeChatStorage()),
        sessionContextServiceProvider.overrideWith((ref) => compactService),
        chatControllerProvider.overrideWith(
          (ref) => ChatController(
            ref,
            sendCoordinator: _NoopChatSendCoordinator(),
            sessionCoordinator: sessionCoordinator,
            summaryController: _NoopChatSummaryController(),
            preferencesController: _NoopChatPreferencesController(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(currentGroupProvider.notifier).state = ChatGroup(
      id: 42,
      title: 'active group',
    );

    final result =
        await container.read(chatControllerProvider).compactCurrentSession();

    expect(compactService.lastGroupId, 42);
    expect(result.didCompactHistory, isTrue);
    expect(sessionCoordinator.loadMessagesCalls, 1);
  });
}

class _SpyChatSummaryController implements ChatSummaryController {
  final cancelledGroups = <int?>[];

  @override
  void cancelAutoSummaryTimer({int? groupId}) {
    cancelledGroups.add(groupId);
  }

  @override
  void scheduleAutoSummary({int? groupId}) {}

  @override
  Future<String?> summarizeAndUpdateTitle() async => null;
}

class _FakeStreamSubscription implements StreamSubscription<void> {
  bool cancelled = false;

  @override
  Future<void> cancel() async {
    cancelled = true;
  }

  @override
  void onData(void Function(void data)? handleData) {}

  @override
  void onDone(void Function()? handleDone) {}

  @override
  void onError(Function? handleError) {}

  @override
  void pause([Future<void>? resumeSignal]) {}

  @override
  void resume() {}

  @override
  bool get isPaused => false;

  @override
  Future<E> asFuture<E>([E? futureValue]) async => futureValue as E;
}

class _TrackingScrollController extends ScrollController {
  int addListenerCalls = 0;

  @override
  void addListener(VoidCallback listener) {
    addListenerCalls += 1;
    super.addListener(listener);
  }
}

class _NoopChatSendCoordinator implements ChatSendCoordinator {
  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {}

  @override
  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  }) async {}

  @override
  Future<void> sendMessage(
    String text, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  }) async {}
}

class _RecordingChatSendCoordinator extends _NoopChatSendCoordinator {
  SendMessageRequest? lastRequest;

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {
    lastRequest = request;
  }
}

class _NoopChatSessionCoordinator implements ChatSessionCoordinator {
  @override
  Future<void> createNewGroup() async {}

  @override
  Future<void> deleteGroup(int id) async {}

  @override
  Future<void> loadCurrentGroup() async {}

  @override
  Future<void> loadGroups() async {}

  @override
  Future<void> loadMessages() async {}

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {}

  @override
  Future<void> selectGroup(ChatGroup group) async {}

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {}
}

class _RecordingChatSessionCoordinator extends _NoopChatSessionCoordinator {
  int loadMessagesCalls = 0;

  @override
  Future<void> loadMessages() async {
    loadMessagesCalls += 1;
  }
}

class _NoopChatSummaryController implements ChatSummaryController {
  @override
  void cancelAutoSummaryTimer({int? groupId}) {}

  @override
  void scheduleAutoSummary({int? groupId}) {}

  @override
  Future<String?> summarizeAndUpdateTitle() async => null;
}

class _NoopChatPreferencesController implements ChatPreferencesController {
  @override
  Future<void> setSystemPrompt(String? prompt) async {}
}

class _SpySessionContextService extends SessionContextService {
  _SpySessionContextService()
      : super(
          chatTurnRepository: _NoopChatTurnRepository(),
          chatEventRepository: _NoopChatEventRepository(),
          snapshotRepository: _NoopSessionContextSnapshotRepository(),
          chatStorage: _FakeChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: SessionTokenBudgetService(),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => '',
          ),
          chatService: ChatService(llm: _ControllerFakeBaseLlm()),
        );

  int? lastGroupId;

  @override
  Future<ManualSessionCompactionResult> compactCompletedHistoryForGroup({
    required int groupId,
    int? keepRecentCompletedTurns,
  }) async {
    lastGroupId = groupId;
    return ManualSessionCompactionResult(
      snapshot: SessionContextSnapshot(
        groupId: groupId,
        summaryText: 'manual summary',
        coveredUntilTurnId: 1,
      ),
      didCompactHistory: true,
    );
  }
}

class _ControllerFakeBaseLlm implements BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    return null;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async => '';
}

class _NoopChatTurnRepository extends ChatTurnRepository {
  _NoopChatTurnRepository() : super(_FakeChatStorage());
}

class _NoopChatEventRepository extends ChatEventRepository {
  _NoopChatEventRepository() : super(_FakeChatStorage());
}

class _NoopSessionContextSnapshotRepository
    extends SessionContextSnapshotRepository {
  _NoopSessionContextSnapshotRepository() : super(_FakeChatStorage());
}

ChatMessage _testMessage(int id, String text) => ChatMessage(
      id: id,
      text: text,
      role: MessageRole.user,
      timestamp: DateTime(2026, 11, 22, id),
    );

SessionRuntimeConfig _testRuntime(int groupId) => SessionRuntimeConfig(
      groupId: groupId,
      providerId: 'test-provider',
      modelId: 'model-$groupId',
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
    );

class _FakeChatStorage implements ChatStorage {
  _FakeChatStorage({
    this.messagesByGroup = const {},
    this.paginatedMessages = const [],
    this.groupMessageCount = 0,
    this.sessionRuntimeConfig,
    this.readRuntime,
    this.readFirstHistory,
    this.readPage,
    this.readLatestGroup,
  });

  final Map<int, List<ChatMessage>> messagesByGroup;
  final List<ChatMessage> paginatedMessages;
  final int groupMessageCount;
  SessionRuntimeConfig? sessionRuntimeConfig;
  final Future<SessionRuntimeConfig?>? readRuntime;
  final Future<List<ChatMessage>> Function()? readFirstHistory;
  final Future<List<ChatMessage>> Function(int groupId)? readPage;
  final Future<ChatGroup?> Function()? readLatestGroup;
  bool _didReadFirstHistory = false;

  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) async => 1;

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async =>
      null;

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async =>
      null;

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async =>
      const [];

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) async {}

  @override
  Future<void> deleteGroup(int groupId) async {}

  @override
  Future<void> deleteGroupMessages(int groupId) async {}

  @override
  Future<void> deleteMessage(int id) async {}

  @override
  Future<List<ChatGroup>> getAllGroups() async => const [];

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) async => const [];

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async => const [];

  @override
  Future<int> getNextEventSequence(int turnId) async => 1;

  @override
  Future<int> getGroupMessageCount(int groupId) async => groupMessageCount;

  @override
  Future<ChatGroup?> getLatestGroup() async => readLatestGroup?.call();

  @override
  Future<ChatGroup?> getGroupById(int id) async => null;

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Stream<ChatMessage> messagesForSearch(int groupId, {int? beforeMessageId}) =>
      Stream.fromIterable((messagesByGroup[groupId] ?? const <ChatMessage>[])
          .where(
              (row) => beforeMessageId == null || row.id! < beforeMessageId));

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async {
    if (!_didReadFirstHistory && readFirstHistory != null) {
      _didReadFirstHistory = true;
      return readFirstHistory!();
    }
    return messagesByGroup[groupId] ?? const [];
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) async {
    final read = readPage;
    return read == null ? paginatedMessages : await read(groupId);
  }

  @override
  Future<ChatTurn?> getTurn(int id) async => null;

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async => const [];

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async => null;

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async => const [];

  @override
  Future<int> insertEvent(ChatEvent event) async => 1;

  @override
  Future<int> insertGroup(ChatGroup group) async => 1;

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) async => 1;

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) async {}

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) async =>
      const [];

  @override
  Future<int> insertSessionContextSnapshot(
          SessionContextSnapshot snapshot) async =>
      1;

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) async {
    sessionRuntimeConfig = config.copyWith(id: 1);
    return 1;
  }

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) async =>
      1;

  @override
  Future<int> insertTurn(ChatTurn turn) async => 1;

  @override
  Future<int> insertTurnStep(ChatTurnStep step) async => 1;

  @override
  Future<bool> testDatabaseConnection() async => true;

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
    int groupId,
  ) async {
    if (groupId == 1 && readRuntime != null) return readRuntime;
    final config = sessionRuntimeConfig;
    if (config?.groupId != groupId) {
      return null;
    }
    return config;
  }

  @override
  Future<void> updateGroupLastMessageTime(int groupId) async {}

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) async {}

  @override
  Future<void> updateGroupSystemPrompt(
      int groupId, String? systemPrompt) async {}

  @override
  Future<void> updateGroupTitle(
    int groupId,
    String title, {
    bool isSummarized = true,
  }) async {}

  @override
  Future<void> updateMessage(int id, String newText) async {}

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) async {}

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) async {}

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) async {}

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) async {
    sessionRuntimeConfig = config;
  }

  @override
  Future<void> updateSessionRuntimeMarker(SessionRuntimeMarker marker) async {}

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required MessageContentType contentType,
    String? payloadJson,
  }) async {}

  @override
  Future<void> updateTurn(ChatTurn turn) async {}

  @override
  Future<void> updateTurnStep(ChatTurnStep step) async {}
}
