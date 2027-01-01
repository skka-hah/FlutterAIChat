import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/memory/memory_session.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
import 'package:ai_chat/services/prompt/user_context_message_builder.dart';
import 'package:ai_chat/models/prompt/runtime_user_context_snapshot.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sideConfig = LLMConfig(
  apiKey: '',
  apiUrl: 'https://example.org',
  model: 'side',
  apiStyle: ApiStyle.chatCompletions,
);

class _SideModel extends Fake implements BaseLLM {
  _SideModel(this.reply);
  final Future<String> Function() reply;
  int calls = 0;

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    calls++;
    expect(config.runtimeConfigOverride, same(_sideConfig));
    expect(availableTools, isEmpty);
    return ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: await reply(),
      providerState: const {},
      isTerminal: true,
    );
  }
}

void main() {
  late Directory temp;
  late FileToolRootService root;
  late MemoryStore store;
  late bool recall;
  late bool save;
  late List<String> requests;
  late List<String> replies;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memory-test-');
    root = FileToolRootService(rootDirectory: temp);
    final guard = FileToolSessionGuard();
    final policy = FileToolPathPolicy(rootService: root);
    store = MemoryStore(FileToolHostAdapters(
      rootService: root,
      sessionGuard: guard,
      pathPolicy: policy,
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService:
          FileToolDiscoveryService(rootService: root, pathPolicy: policy),
      writeService:
          FileToolWriteService(rootService: root, sessionGuard: guard),
    ));
    save = true;
    recall = true;
    requests = [];
    replies = [];
  });
  tearDown(() => temp.delete(recursive: true));

  MemorySession start({MemoryDecision? decide}) => MemorySession(
        store: store,
        canRecall: () async => recall,
        canSave: () async => save,
        decide: decide ??
            (prompt, input) async {
              requests.add(input);
              return replies.removeAt(0);
            },
      );

  ChatEvent event(String content,
          {ChatEventType type = ChatEventType.userMessage,
          Map<String, dynamic>? data}) =>
      ChatEvent(
          turnId: 8,
          groupId: 9,
          sequence: 1,
          eventType: type,
          content: content,
          payloadJson: data);

  Future<void> seed() =>
      store.save(name: '口味', description: '餐食偏好', type: 'user', text: '少放盐');

  final sessions = Provider(
      (ref) => (int id) => createMemorySession(ref, _sideConfig, groupId: id));
  ProviderContainer providers(SharedPreferences prefs, _SideModel model) {
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      appSettingsRepositoryProvider.overrideWithValue(
        AppSettingsRepository(prefs),
      ),
      memoryStoreProvider.overrideWithValue(store),
      chatServiceProvider.overrideWithValue(ChatService(llm: model)),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  test('both choices are independent and default to off across launches',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(prefs);
    expect(repository.useSavedMemory, isFalse);
    expect(repository.saveMemoryAutomatically, isFalse);
    await repository.saveMemoryAccess(recall: true);
    expect(AppSettingsRepository(prefs).useSavedMemory, isTrue);
    expect(repository.saveMemoryAutomatically, isFalse);
    await repository.saveMemoryAccess(save: true, recall: false);
    expect(repository.useSavedMemory, isFalse);
    expect(AppSettingsRepository(prefs).saveMemoryAutomatically, isTrue);
  });

  test('forms exactly once after completion, from visible user text only',
      () async {
    replies.add(
        '{"id":null,"name":"排版","description":"文档格式","type":"feedback","text":"用公制单位"}');
    final session = start();
    final transcript = [
      event('Use metric units.'),
      event('runtime', data: {'userMessageKind': 'systemReminder'}),
      event('private tool output', type: ChatEventType.toolResult),
      event('reasoning', type: ChatEventType.assistantReasoningDelta),
    ];
    expect(await session.runtimeContext(transcript), isEmpty);
    expect(requests, isEmpty);
    await Future.wait([session.complete(), session.complete()]);
    expect(jsonDecode(requests.single)['messages'], ['Use metric units.']);
    expect((await store.list()).single.text, '用公制单位');
    final index = await root.resolveFile('memories/MEMORY.md').readAsString();
    expect(index, contains('[排版]'));
    expect(index, isNot(contains('用公制单位')));
  });

  test('recall is bounded, deduplicated and exists only in runtime context',
      () async {
    await seed();
    save = false;
    replies.add('{"ignore":false,"ids":[0,0,99,"bad"]}');
    final session = start();
    final user = event('晚餐吃什么？');
    final recalled = await session.runtimeContext([user]);
    expect(recalled, contains('少放盐'));
    final extra = event('secret', type: ChatEventType.toolResult);
    expect(await session.runtimeContext([user, extra]), recalled);
    await session.complete();
    expect(requests.single, isNot(contains('少放盐')));
    final context = const UserContextMessageBuilder().buildMessages(
      snapshot: const RuntimeUserContextSnapshot(
          currentDateText: 'today', agentsMdText: ''),
      memory: recalled,
    );
    expect(context.single.text, contains('少放盐'));
    expect(user.content, '晚餐吃什么？');
  });

  test('ignore decision blocks both lookup and automatic updates', () async {
    await seed();
    replies.add('{"ignore":true,"ids":[0]}');
    final session = start();
    expect(await session.runtimeContext([event('请用全新的视角讨论')]), isEmpty);
    await session.complete();
    expect(requests, hasLength(1));
    expect((await store.list()).single.text, '少放盐');
  });

  test('deletion during selection cannot redirect an id to a different note',
      () async {
    await seed();
    final original = (await store.list()).single;
    final began = Completer<void>();
    final answer = Completer<String>();
    final session = start(decide: (a, b) {
      began.complete();
      return answer.future;
    });
    final pending = session.runtimeContext([event('晚餐吃什么？')]);
    await began.future;
    await store.delete(original);
    await store.save(name: '写作', description: '邮件', type: 'user', text: '用短句');
    answer.complete('{"ignore":false,"ids":[0]}');
    expect(await pending, isEmpty);
  });

  test('editing and unindexing remove stale context between planner steps',
      () async {
    await seed();
    await store.save(name: '早餐', description: '饮料', type: 'user', text: '喝茶');
    replies.add('{"ignore":false,"ids":[0,1]}');
    final session = start();
    final events = [event('早餐建议')];
    expect(await session.runtimeContext(events), contains('少放盐'));
    final original = (await store.list()).firstWhere((t) => t.name == '口味');
    await store.save(
        original: original,
        name: original.name,
        description: original.description,
        type: original.type,
        text: '改用香料');
    final next = await session.runtimeContext(events);
    expect(next, contains('喝茶'));
    expect(next, isNot(contains('少放盐')));
    expect(next, isNot(contains('改用香料')));
    await root.resolveFile('memories/MEMORY.md').writeAsString('');
    expect(await session.runtimeContext(events), isEmpty);
    expect(requests, hasLength(1));
  });

  test('disabling and re-enabling recall does not replay cached user text',
      () async {
    await seed();
    replies.add('{"ignore":false,"ids":[0]}');
    final session = start();
    expect(await session.runtimeContext([event('晚餐')]), contains('少放盐'));
    recall = false;
    final revised = [event('换个话题')];
    expect(await session.runtimeContext(revised), isEmpty);
    recall = true;
    expect(await session.runtimeContext(revised), isEmpty);
  });

  test('deletion is safe even without bootstrap', () async {
    final bare = ProviderContainer();
    addTearDown(bare.dispose);
    expect(bare.read(canPauseMemoryProvider), isFalse);
    await bare.read(memoryPausedProvider(4).notifier).clear();
  });

  test('unpausing leaves the global file policy in force', () async {
    await seed();
    SharedPreferences.setMockInitialValues({});
    final model = _SideModel(() async => '{"ignore":false,"ids":[0]}');
    final container = providers(await SharedPreferences.getInstance(), model);
    final settings = container.read(appSettingsRepositoryProvider);
    await settings.saveMemoryAccess(recall: true, save: true);
    await settings.addBlockedToolName('Read');
    final actions = container.read(memoryPausedProvider(9).notifier);
    await actions.setPaused(true);
    await actions.setPaused(false);
    final session = container.read(sessions)(9)!;
    expect(await session.runtimeContext([event('晚饭')]), isEmpty);
    await session.complete();
    expect(model.calls, 0);
    expect(await settings.getBlockedToolNames(), contains('Read'));
  });

  test('deleted conversations cannot finish a pending background write',
      () async {
    SharedPreferences.setMockInitialValues({});
    final began = Completer<void>();
    final reply = Completer<String>();
    final model = _SideModel(() {
      began.complete();
      return reply.future;
    });
    final container = providers(await SharedPreferences.getInstance(), model);
    await container
        .read(appSettingsRepositoryProvider)
        .saveMemoryAccess(save: true);
    final session = container.read(sessions)(9)!;
    await session.runtimeContext([event('温度默认用摄氏度')]);
    final pending = session.complete();
    await began.future;
    await container.read(memoryPausedProvider(9).notifier).clear();
    reply.complete(
        '{"id":null,"name":"单位","description":"温度","type":"user","text":"摄氏度"}');
    await pending;
    expect(await store.list(), isEmpty);
  });

  test('pause is persistent and scoped to a single conversation', () async {
    await seed();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final model = _SideModel(() async => '{"ignore":false,"ids":[0]}');
    final first = providers(prefs, model);
    expect(first.read(canPauseMemoryProvider), isFalse);
    await first
        .read(appSettingsRepositoryProvider)
        .saveMemoryAccess(recall: true, save: true);
    first.invalidate(memoryAccessProvider);
    expect(first.read(canPauseMemoryProvider), isTrue);
    expect(await first.read(memoryPausedProvider(9).notifier).setPaused(true),
        isTrue);
    final next = providers(prefs, model);
    expect(next.read(memoryPausedProvider(9)), isTrue);
    expect(next.read(sessions)(9), isNull);
    expect(model.calls, 0);
    expect(next.read(memoryPausedProvider(8)), isFalse);
    final other = next.read(sessions)(8)!;
    expect(await other.runtimeContext([event('晚饭')]), contains('少放盐'));
    expect(model.calls, 1);
    await next.read(memoryPausedProvider(9).notifier).clear();
    expect(providers(prefs, model).read(memoryPausedProvider(9)), isFalse);
    expect(next.read(memoryAccessProvider), (recall: true, save: true));
    expect((await store.list()).single.text, '少放盐');
  });

  for (final reading in [true, false]) {
    test('a rapid global off/on cannot revive ${reading ? 'recall' : 'save'}',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final began = Completer<void>();
      final reply = Completer<String>();
      final model = _SideModel(() {
        began.complete();
        return reply.future;
      });
      final container = providers(prefs, model);
      final settings = AppSettingsRepository(prefs);
      await settings.saveMemoryAccess(recall: reading, save: !reading);
      final session = container.read(sessions)(9)!;
      final events = [event('晚餐偏好清淡')];
      final context = session.runtimeContext(events);
      if (!reading) await context;
      final write = reading ? null : session.complete();
      await began.future;
      await settings.saveMemoryAccess(recall: false, save: false);
      await settings.saveMemoryAccess(recall: reading, save: !reading);
      reply.complete(reading
          ? '{"ignore":false,"ids":[0]}'
          : '{"id":0,"name":"口味","description":"偏好","type":"user","text":"迟到的更改"}');
      expect(await context, isEmpty);
      await write;
      expect(await session.runtimeContext(events), isEmpty);
      expect((await store.list()).single.text, '少放盐');
      expect(container.read(sessions)(9), isNotNull);
      expect(model.calls, 1);
    });

    test('pause and resume invalidate pending ${reading ? 'recall' : 'save'}',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final began = Completer<void>();
      final reply = Completer<String>();
      final model = _SideModel(() {
        began.complete();
        return reply.future;
      });
      final container = providers(prefs, model);
      await container
          .read(appSettingsRepositoryProvider)
          .saveMemoryAccess(recall: reading, save: true);
      final actions = container.read(memoryPausedProvider(9).notifier);
      final session = container.read(sessions)(9)!;
      final events = [event('我更喜欢清淡的食物')];
      final context = session.runtimeContext(events);
      if (!reading) expect(await context, isEmpty);
      final write = reading ? null : session.complete();
      await began.future;
      final change = actions.setPaused(true);
      expect(container.read(memoryPausedProvider(9)), isTrue);
      expect(container.read(sessions)(9), isNull);
      expect(await change, isTrue);
      expect(await actions.setPaused(false), isTrue);
      expect(container.read(sessions)(9), isNotNull);
      reply.complete(reading
          ? '{"ignore":false,"ids":[0]}'
          : '{"id":0,"name":"口味","description":"偏好","type":"user","text":"晚到的更新"}');
      expect(await context, isEmpty);
      await write;
      expect(await session.runtimeContext(events), isEmpty);
      await session.complete();
      expect(model.calls, 1);
      expect((await store.list()).single.text, '少放盐');
    });
  }

  test('a late correction cannot restore a topic removed from the index',
      () async {
    await seed();
    recall = false;
    final topic = (await store.list()).single;
    final index = root.resolveFile('memories/MEMORY.md');
    final began = Completer<void>();
    final reply = Completer<String>();
    final session = start(decide: (_, __) {
      began.complete();
      return reply.future;
    });
    await session.runtimeContext([event('我现在改用香料调味')]);
    final pending = session.complete();
    await began.future;
    await index.writeAsString('');
    reply.complete(
        '{"id":0,"name":"口味","description":"调味","type":"user","text":"用香料"}');
    await pending;
    expect(await store.list(), isEmpty);
    expect(await root.resolveFile('memories/${topic.path}').readAsString(),
        contains('少放盐'));
  });

  test('manual file actions, attachments and oversized turns are excluded',
      () async {
    await seed();
    for (final excluded in [
      event('explicit write', type: ChatEventType.assistantToolCall, data: {
        'arguments': {'file_path': '/memories/demo.md'}
      }),
      event('changed', type: ChatEventType.toolResult, data: {
        'data': {'filePath': '/memories/test.md'}
      }),
      event('a doc', data: {
        'attachments': [
          {'path': 'doc'}
        ]
      }),
      event('x' * 2450),
    ]) {
      final session = start();
      expect(
          await session.runtimeContext([event('visible'), excluded]), isEmpty);
      await session.complete();
    }
    expect(requests, isEmpty);
  });

  test('corrections update the original file and manual deletion wins a race',
      () async {
    await seed();
    recall = false;
    final original = (await store.list()).single;
    replies.add(
        '{"id":0,"name":"口味","description":"烹饪","type":"user","text":"可以正常放盐"}');
    final session = start();
    await session.runtimeContext([event('可以正常放盐')]);
    await session.complete();
    final updated = (await store.list()).single;
    expect(updated.path, original.path);
    expect(updated.text, '可以正常放盐');
    await store.delete(updated);
    await expectLater(
        store.save(
            original: updated,
            name: '口味',
            description: '烹饪',
            type: 'user',
            text: '迟到的修改'),
        throwsStateError);
    expect(await store.list(), isEmpty);
    expect(await root.resolveFile('memories/MEMORY.md').exists(), isTrue);
    expect(
        await root.resolveFile('memories/${updated.path}').exists(), isFalse);
  });

  test('switching off during extraction discards the pending result', () async {
    final began = Completer<void>();
    final reply = Completer<String>();
    final session = start(decide: (instruction, data) {
      began.complete();
      return reply.future;
    });
    await session.runtimeContext([event('I usually prefer concise answers')]);
    final pending = session.complete();
    await began.future;
    save = false;
    reply.complete(
        '{"id":null,"name":"回复","description":"格式","type":"user","text":"简短"}');
    await pending;
    expect(await store.list(), isEmpty);
  });

  test('bad targets, malformed extraction and side failures are nonfatal',
      () async {
    recall = false;
    for (final response in [
      '{}',
      'not json',
      '{"id":42}',
      '{"id":"../escape.md"}',
      '{"id":null,"name":"bad","type":"unknown","description":"desc","text":"bad"}'
    ]) {
      replies.add(response);
      final session = start();
      await session.runtimeContext([event('user message')]);
      await session.complete();
    }
    final session = start(decide: (a, b) async => throw StateError('timeout'));
    await session.runtimeContext([event('user message')]);
    await session.complete();
    expect(await store.list(), isEmpty);
  });

  test('the memory index cannot read a workspace file or a symlink', () async {
    await seed();
    final topic = (await store.list()).single;
    final file = root.resolveFile('memories/${topic.path}');
    await file.copy(root.resolveHostPath('outside.md'));
    await Link(root.resolveHostPath('memories/link.md')).create(file.path);
    await root.resolveFile('memories/MEMORY.md').writeAsString(
        '- [a](../outside.md)\n- [b](link.md)\n- [c](MEMORY.md)');
    expect(await store.list(), isEmpty);
  });

  group('readOnly worker memory session', () {
    final readOnlySessions = Provider(
      (ref) => (int id, {int? homeGroupId}) => createMemorySession(
            ref,
            _sideConfig,
            groupId: id,
            readOnly: true,
            inheritedPauseGroupId: homeGroupId,
          ),
    );

    test(
        'recalls saved topics when enabled and never saves or calls side model on complete',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final model = _SideModel(() async => '{"ignore":false,"ids":[0]}');
      final container = providers(await SharedPreferences.getInstance(), model);
      await container
          .read(appSettingsRepositoryProvider)
          .saveMemoryAccess(recall: true, save: true);

      final session = container.read(readOnlySessions)(42, homeGroupId: 10)!;
      expect(await session.canSave(), isFalse);
      final recalled = await session.runtimeContext([event('晚餐吃什么？')]);
      expect(recalled, contains('少放盐'));
      expect(model.calls, 1);

      await session.complete();
      expect(model.calls, 1);
      expect((await store.list()).map((topic) => topic.text), ['少放盐']);
    });

    test('returns null early when recall is disabled even if save is enabled',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final model = _SideModel(() async => '{"ignore":false,"ids":[0]}');
      final container = providers(await SharedPreferences.getInstance(), model);
      await container
          .read(appSettingsRepositoryProvider)
          .saveMemoryAccess(recall: false, save: true);

      expect(container.read(readOnlySessions)(42, homeGroupId: 10), isNull);
      expect(container.read(sessions)(42), isNotNull);
      expect(model.calls, 0);
    });

    test('respects Read tool block and assistant home or worker memory pause',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final model = _SideModel(() async => '{"ignore":false,"ids":[0]}');
      final container = providers(await SharedPreferences.getInstance(), model);
      final settings = container.read(appSettingsRepositoryProvider);
      await settings.saveMemoryAccess(recall: true, save: true);

      // Pausing assistant home group prevents creating a worker memory session.
      await container.read(memoryPausedProvider(10).notifier).setPaused(true);
      expect(container.read(readOnlySessions)(42, homeGroupId: 10), isNull);

      // Resuming assistant home allows creation; pausing worker itself blocks it.
      await container.read(memoryPausedProvider(10).notifier).setPaused(false);
      expect(container.read(readOnlySessions)(42, homeGroupId: 10), isNotNull);
      await container.read(memoryPausedProvider(42).notifier).setPaused(true);
      expect(container.read(readOnlySessions)(42, homeGroupId: 10), isNull);

      // Blocking Read tool blocks recall even when unpaused.
      await container.read(memoryPausedProvider(42).notifier).setPaused(false);
      await settings.addBlockedToolName('Read');
      final session = container.read(readOnlySessions)(42, homeGroupId: 10)!;
      expect(await session.runtimeContext([event('晚餐吃什么？')]), isEmpty);
      expect(model.calls, 0);
    });

    test('pausing assistant home invalidates an in-flight worker recall',
        () async {
      await seed();
      SharedPreferences.setMockInitialValues({});
      final began = Completer<void>();
      final reply = Completer<String>();
      final model = _SideModel(() {
        began.complete();
        return reply.future;
      });
      final container = providers(await SharedPreferences.getInstance(), model);
      await container
          .read(appSettingsRepositoryProvider)
          .saveMemoryAccess(recall: true, save: true);

      final session = container.read(readOnlySessions)(42, homeGroupId: 10)!;
      final pending = session.runtimeContext([event('晚餐吃什么？')]);
      await began.future;

      final homePause = container.read(memoryPausedProvider(10).notifier);
      await homePause.setPaused(true);
      await homePause.setPaused(false);

      reply.complete('{"ignore":false,"ids":[0]}');
      expect(await pending, isEmpty);
      expect(await session.runtimeContext([event('晚餐吃什么？')]), isEmpty);
      expect(model.calls, 1);
    });
  });
}
