import 'dart:async';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultChatSendCoordinator', () {
    setUpAll(initSendCoordinatorTestDatabase);

    test('persists image attachments on the user message before agent loop',
        () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '分析这张图',
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  localPath: '/tmp/demo.png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final persisted = await databaseHelper.getMessagesByGroup(groupId);
      final userMessage = persisted.singleWhere((message) => message.isUser);
      expect(userMessage.attachments, hasLength(1));
      expect(userMessage.attachments.single.fileName, 'demo.png');
    });

    test('persists trace turn id into runtime context before agent loop',
        () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            'trace this turn',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      expect(harness.recordedTurns, isNotEmpty);
      final runtimeContext = harness.recordedTurns.single
          .providerStateJson?['runtime_context'] as Map<String, dynamic>?;
      final traceTurnId = runtimeContext?['trace_turn_id'] as String?;
      expect(traceTurnId, isNotNull);
      expect(traceTurnId, isNotEmpty);
      expect(traceTurnId, startsWith('turn_'));
    });

    test('retains image-only messages and attachments on reload', () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '',
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  localPath: '/tmp/demo.png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final inMemoryUserMessages = container
          .read(messagesProvider)
          .where((message) => message.isUser)
          .toList();
      expect(inMemoryUserMessages, hasLength(1));
      expect(inMemoryUserMessages.single.text, isEmpty);
      expect(inMemoryUserMessages.single.attachments, hasLength(1));

      final persisted = await databaseHelper.getMessagesByGroup(groupId);
      final photoMessage = persisted.singleWhere((message) => message.isUser);
      expect(photoMessage.text, isEmpty);
      expect(photoMessage.attachments.single.localId, 'att-1');
    });

    test('releasing a scheduler slot never dismisses a later draft', () async {
      final db = createTestDatabaseHelper('draft_persistence');
      final focus = SubmissionFocusNode();
      addTearDown(focus.dispose);
      final container = await createSendCoordinatorContainer(
        databaseHelper: db,
        focusNode: focus,
        harness: FakeTurnHarness(databaseHelper: db, events: const []),
      );
      addTearDown(container.dispose);
      final id = await db.insertGroup(ChatGroup(title: 'Queued'));
      container.read(currentGroupProvider.notifier).state =
          await db.getGroupById(id);
      final runs = container.read(agentRunManagerProvider);
      final release = Completer<void>();
      final blockers = List.generate(
          runs.maxConcurrentRuns,
          (_) => runs.startDetached(execute: (_) async {
                await release.future;
                return AgentRunOutcome.completed;
              }));
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await Future.wait(blockers.map((run) => run.done));
      });
      final send = container.read(chatControllerProvider).sendMessage('first');
      expect(runs.mainTurnForGroup(id)!.phase, AgentRunPhase.queued);
      expect(focus.dismissals, 1);
      container.read(textControllerProvider).text = 'still editing';
      release.complete();
      await send;
      expect(focus.dismissals, 1);
      expect(container.read(textControllerProvider).text, 'still editing');
    });

    test('only the first nonempty request persists and names a draft group',
        () async {
      final database = createTestDatabaseHelper('draft_persistence');
      final focus = SubmissionFocusNode();
      addTearDown(focus.dispose);
      final container = await createSendCoordinatorContainer(
        databaseHelper: database,
        harness: FakeTurnHarness(databaseHelper: database, events: const []),
        focusNode: focus,
        settingsRepository: await createSendCoordinatorSettingsRepository(
          defaultProviderId: 'local',
          defaultModelId: 'test',
          providers: const [
            LlmProviderConfig(
              id: 'local',
              name: 'Local',
              apiKey: '',
              baseUrl: 'https://local.example/v1',
              models: [LlmProviderModel(id: 'test', name: 'test')],
            ),
          ],
        ),
      );
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider);
      final count = (await database.getAllGroups()).length;

      await controller.createNewGroup();
      await controller.sendMessage('   ');
      expect(container.read(currentGroupProvider)?.id, isNull);
      expect(await database.getAllGroups(), hasLength(count));
      expect(focus.dismissals, 0);

      await controller.sendMessage('帮我整理旅行清单');
      expect(focus.dismissals, 1);
      final group = container.read(currentGroupProvider)!;
      expect(group.id, isNotNull);
      expect(group.title, '帮我整理旅行清单');
      expect((await database.getGroupById(group.id!))?.title, group.title);
      expect(await database.getAllGroups(), hasLength(count + 1));
    });

    test('creates a draft current group when send starts without one',
        () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      expect(container.read(currentGroupProvider), isNull);

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '分析这张图',
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  localPath: '/tmp/demo.png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      expect(container.read(currentGroupProvider), isNotNull);
      final allMessages = container.read(messagesProvider);
      expect(allMessages.where((message) => message.role == MessageRole.user),
          hasLength(1));
    });

    test(
        'persists current draft session runtime config when first send creates the group',
        () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      container.read(currentSessionRuntimeConfigProvider.notifier).state =
          SessionRuntimeConfig(
        groupId: SessionRuntimeConfigService.draftGroupId,
        providerId: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '打一声招呼',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final currentGroup = container.read(currentGroupProvider);
      expect(currentGroup?.id, isNotNull);

      final runtimeConfig = await databaseHelper.getSessionRuntimeConfigByGroup(
        currentGroup!.id!,
      );
      expect(runtimeConfig, isNotNull);
      expect(runtimeConfig!.providerId, 'anthropic');
      expect(runtimeConfig.modelId, 'claude-sonnet-4-5');
      expect(
          runtimeConfig.providerStyle, ChatTurnProviderStyle.anthropicMessages);
    });

    test('a failed image turn does not claim that the model accepts images',
        () async {
      final storage = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: storage,
        events: const [],
        runTurnFailureCode: 'planner_request_failed',
      );
      final settings = await createSendCoordinatorSettingsRepository(
        defaultProviderId: boundTestProvider.id,
        defaultModelId: 'original',
        providers: [boundTestProvider],
      );
      final container = await createSendCoordinatorContainer(
          databaseHelper: storage,
          harness: harness,
          settingsRepository: settings);
      addTearDown(container.dispose);
      final id = await storage.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: id, title: 'group');
      container.read(currentSessionRuntimeConfigProvider.notifier).state =
          boundTestRuntime(id);
      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '分析这张图',
              allowUnsupportedImageInputAttempt: true,
              attachments: [
                ChatAttachment.image(
                  localId: 'photo',
                  fileName: 'photo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream: () {},
          );
      expect((await storage.getTurnsByGroup(id)).single.status,
          ChatTurnStatus.failed);
      expect(
          await settings.getRuntimeImageInputSupport(
              providerId: boundTestProvider.id, modelId: 'original'),
          isNull);
    });

    test(
        'allows image attachments to continue when request explicitly overrides unsupported image guard',
        () async {
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        llm: createImageUnsupportedBaseLlm(),
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '分析这张图',
              allowUnsupportedImageInputAttempt: true,
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  localPath: '/tmp/demo.png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      final allMessages = await databaseHelper.getMessagesByGroup(groupId);
      expect(
        allMessages.where((message) => message.role == MessageRole.user),
        hasLength(1),
      );
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
    });

    test(
        'prefers runtime capability override over static unsupported model flag',
        () async {
      SharedPreferences.setMockInitialValues({});
      final databaseHelper = createTestDatabaseHelper('draft_persistence');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final settingsRepository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'chat',
          defaultModelId: 'text-only-model',
          providers: [
            LlmProviderConfig(
              id: 'chat',
              name: 'Chat Provider',
              apiKey: 'key',
              baseUrl: 'https://example.com/v1/chat/completions',
              models: [
                LlmProviderModel(
                  id: 'text-only-model',
                  name: 'Text Only Model',
                  supportsImageInput: false,
                ),
              ],
            ),
          ],
        ),
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        settingsRepository: settingsRepository,
      );
      addTearDown(container.dispose);
      await settingsRepository.saveRuntimeImageInputSupport(
        providerId: 'chat',
        modelId: 'text-only-model',
        supportsImageInput: true,
      );

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      await container.read(chatSendCoordinatorProvider).sendMessageRequest(
            SendMessageRequest(
              text: '分析这张图',
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  localPath: '/tmp/demo.png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      expect(harness.recordedTurns, isNotEmpty);
      final runtimeContext = harness.recordedTurns.single
          .providerStateJson?['runtime_context'] as Map<String, dynamic>?;
      final rawAttachments = runtimeContext?['user_attachments'] as List?;
      expect(rawAttachments, isNotNull);
      expect(rawAttachments, hasLength(1));
      expect(rawAttachments!.single['localId'], 'att-1');
    });
  });
}
