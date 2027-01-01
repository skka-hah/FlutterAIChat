import 'dart:async';

import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
import 'package:ai_chat/widgets/assistant_tasks_panel.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/tool_renderers/assistant_task_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _task = AssistantTask(
  id: 12,
  assistantGroupId: 2,
  groupId: 3,
  title: '整理出差日程',
  requestState: AssistantTaskRequestState.queued,
  latestRequestId: 1,
  latestPrompt: '按日期列出行程',
);

const _taskTools = ['delegate_assistant_task', 'continue_assistant_task'];

void main() {
  testWidgets('drawer opens the assistant once without a second task shortcut',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final ordinary = ChatGroup(id: 1, title: '工作讨论');
    final home = ChatGroup(id: 2, title: '个人助手');
    final task = ChatGroup(id: 3, title: _task.title);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final tasksState = StateProvider<List<AssistantTaskView>>((ref) => const []);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(preferences)),
      assistantTaskServiceProvider.overrideWith(
        (ref) => _ServiceStub(workerGroupIds: {task.id!}),
      ),
      assistantTasksProvider.overrideWith((ref) async => ref.watch(tasksState)),
      assistantHomeGroupIdProvider.overrideWith((ref) => home.id),
      assistantTaskNavigatorProvider.overrideWith(
        (ref) => _NavigatorStub(ref, (id) {
          if (id != null) return false;
          ref.read(currentGroupProvider.notifier).state = home;
          return true;
        }),
      ),
    ]);
    addTearDown(container.dispose);
    container.read(groupsProvider.notifier).setGroups([ordinary, home, task]);
    container.read(currentGroupProvider.notifier).state = ordinary;

    final scaffold = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          key: scaffold,
          drawer: const ChatDrawer(),
          body: const SizedBox.expand(),
        ),
      ),
    ));

    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(find.text('小伴'), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer-chat-2')), findsNothing);
    // Worker chats are hidden from the default drawer list to avoid clutter.
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsNothing);

    // Worker chats remain searchable with their delegation badge.
    await tester.tap(find.byKey(const ValueKey('drawer-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-drawer-search')),
      '出差',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('drawer-chat-3')),
        matching: find.text('小伴交办'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭搜索').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsNothing);

    // Selecting a worker chat keeps it visible in the drawer.
    container.read(currentGroupProvider.notifier).state = task;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsOneWidget);
    container.read(currentGroupProvider.notifier).state = ordinary;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsNothing);

    final homeButton = find.byKey(const ValueKey('drawer-assistant-home'));
    // Live delegated task badge appears on the assistant drawer entry.
    expect(find.byKey(const ValueKey('drawer-assistant-task-badge')),
        findsNothing);
    container.read(tasksState.notifier).state = const [
      AssistantTaskView(task: _task, status: AssistantTaskViewStatus.running),
    ];
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: homeButton,
        matching: find.text('1 进行中'),
      ),
      findsOneWidget,
    );
    container.read(tasksState.notifier).state = const [
      AssistantTaskView(
          task: _task, status: AssistantTaskViewStatus.awaitingUser),
    ];
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: homeButton,
        matching: find.text('1 待处理'),
      ),
      findsOneWidget,
    );
    container.read(tasksState.notifier).state = const [];
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('drawer-assistant-task-badge')),
        findsNothing);
    container
        .read(chatSendStateForGroupProvider(home.id!).notifier)
        .setPhase(ChatSendPhase.streamingResponse);
    await tester.pump();
    expect(
      find.descendant(of: homeButton, matching: find.byTooltip('生成中')),
      findsOneWidget,
    );
    container
        .read(chatSendStateForGroupProvider(home.id!).notifier)
        .setPhase(ChatSendPhase.idle);
    await tester.pump();
    expect(
        find.descendant(of: homeButton, matching: find.byType(AssistantAvatar)),
        findsOneWidget);
    expect(tester.getSize(homeButton).height, greaterThanOrEqualTo(44));
    expect(tester.getSemantics(find.text('小伴')),
        containsSemantics(isSelected: false));
    await tester.tap(homeButton);
    await tester.pumpAndSettle();
    expect(container.read(currentGroupProvider)?.id, home.id);
    expect(scaffold.currentState!.isDrawerOpen, isFalse);

    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    await container.read(assistantDisplayNameProvider.notifier).save('栗子');
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('栗子')),
        containsSemantics(isSelected: true));
    expect(find.byKey(const ValueKey('drawer-assistant-tasks')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final persistent in [false, true]) {
    testWidgets(
        'drawer starts a fresh regular chat from the assistant when no history exists (persistent: $persistent)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(persistent ? 1200 : 390, 844);
      addTearDown(tester.view.reset);
      const defaults = LlmLocalDefaults(
        defaultProviderId: 'claude',
        defaultModelId: 'sonnet',
        providers: [
          LlmProviderConfig(
            id: 'claude',
            name: 'Claude',
            apiKey: 'test',
            baseUrl: 'https://example.com/v1/messages',
            models: [
              LlmProviderModel(id: 'sonnet', name: ''),
              LlmProviderModel(id: 'pro', name: ''),
            ],
          ),
        ],
      );
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final storage = WebChatStorage(preferences);
      final home = ChatGroup(
        id: 2,
        title: '个人助手',
        systemPrompt: 'assistant-only',
      );
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => defaults,
      );
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(storage),
        appSettingsRepositoryProvider.overrideWithValue(repository),
        assistantTaskServiceProvider.overrideWith((ref) => _ServiceStub()),
        assistantHomeGroupIdProvider.overrideWith((ref) => home.id),
      ]);
      addTearDown(container.dispose);
      container.read(groupsProvider.notifier).setGroups([home]);
      container.read(currentGroupProvider.notifier).state = home;
      container.read(systemPromptProvider.notifier).state = home.systemPrompt;
      container.read(currentSessionRuntimeConfigProvider.notifier).state =
          SessionRuntimeConfig(
        groupId: home.id!,
        providerId: 'claude',
        modelId: 'pro',
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
      );

      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            key: scaffold,
            drawer: persistent ? null : const ChatDrawer(),
            body: persistent
                ? const SizedBox(
                    width: 310, child: ChatDrawer(persistent: true))
                : const SizedBox.shrink(),
          ),
        ),
      ));

      if (!persistent) {
        scaffold.currentState!.openDrawer();
        await tester.pumpAndSettle();
      }
      expect(tester.getSemantics(find.text('小伴')),
          containsSemantics(isSelected: true));
      expect(find.byKey(const ValueKey('drawer-chat-2')), findsNothing);
      final newChat = find.byKey(const ValueKey('drawer-new-chat'));
      expect(newChat, findsOneWidget);
      expect(tester.getSize(newChat).shortestSide, greaterThanOrEqualTo(44));

      await tester.tap(newChat);
      await tester.pumpAndSettle();

      if (!persistent) {
        expect(scaffold.currentState!.isDrawerOpen, isFalse);
      }
      final next = container.read(currentGroupProvider);
      expect(next, isNotNull);
      expect(next!.id, isNull);
      expect(next.title, '新对话 1');
      expect(next.systemPrompt, isNull);
      expect(container.read(currentSessionRuntimeConfigProvider)?.modelId,
          'sonnet');

      if (!persistent) {
        scaffold.currentState!.openDrawer();
        await tester.pumpAndSettle();
      }
      expect(tester.getSemantics(find.text('小伴')),
          containsSemantics(isSelected: false));
      expect(tester.getSemantics(find.text('新对话 1')),
          containsSemantics(isSelected: true));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'assistant directory marks only active work and retains row navigation',
      (tester) async {
    final selected = <int?>[];
    final completed = StateProvider<bool>((ref) => false);
    final result = Completer<List<AssistantTaskView>>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        assistantTasksProvider.overrideWith((ref) async {
          if (ref.watch(completed)) return result.future;
          return const [
            AssistantTaskView(
                task: _task, status: AssistantTaskViewStatus.running)
          ];
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                      onPressed: () async =>
                          selected.add(await showAssistantTasksPanel(context)),
                      child: const Text('任务'),
                    ))),
      ),
    ));
    await tester.tap(find.text('任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final row = find.byType(AssistantTaskRow);
    expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    expect(
        tester.getSemantics(row),
        containsSemantics(
            isButton: true, label: '${_task.title}\n进行中', hint: '打开任务对话'));
    expect(selected, isEmpty);
    final original = tester.element(row);
    ProviderScope.containerOf(original, listen: false)
        .read(completed.notifier)
        .state = true;
    await tester.pump();
    expect(tester.element(row), same(original));
    expect(find.text('正在读取任务'), findsNothing);
    result.complete(const [
      AssistantTaskView(task: _task, status: AssistantTaskViewStatus.completed)
    ]);
    await tester.pumpAndSettle();
    expect(tester.element(row), same(original));
    expect(find.byType(ActionMark), findsNothing);
    await tester.tap(find.descendant(of: row, matching: find.text('已完成')));
    await tester.pumpAndSettle();
    expect(selected, [_task.id]);
    expect(find.byType(ActionMark), findsNothing);
  });

  testWidgets(
      'retrying the task directory stays in the sheet until explicitly closed',
      (tester) async {
    final pending = Completer<List<AssistantTaskView>>();
    var reads = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        assistantTasksProvider.overrideWith((ref) async {
          if (++reads == 1) throw StateError('internal failure');
          return pending.future;
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                      onPressed: () => showAssistantTasksPanel(context),
                      child: const Text('任务'),
                    ))),
      ),
    ));
    await tester.tap(find.text('任务'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取任务'), findsOneWidget);
    expect(find.textContaining('internal failure'), findsNothing);
    expect(reads, 1);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.text('正在读取任务'), findsOneWidget);
    expect(find.byType(ActionMark), findsOneWidget);
    pending.complete([]);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text('暂无交办任务'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('任务'), findsOneWidget);
  });

  for (final tool in _taskTools) {
    testWidgets('$tool receipt follows current status and opens its own task',
        (tester) async {
      final status = StateProvider<AssistantTaskViewStatus>(
          (ref) => AssistantTaskViewStatus.running);
      final home = ChatGroup(id: 2, title: '个人助手');
      final calls = <int?>[];
      final container = ProviderContainer(overrides: [
        assistantHomeGroupIdProvider.overrideWith((ref) => home.id),
        assistantTaskViewProvider.overrideWith(
          (ref, id) async => id == _task.id
              ? AssistantTaskView(task: _task, status: ref.watch(status))
              : null,
        ),
        assistantTaskNavigatorProvider.overrideWith(
          (ref) => _NavigatorStub(ref, (id) {
            calls.add(id);
            return true;
          }),
        ),
      ]);
      addTearDown(container.dispose);
      container.read(currentGroupProvider.notifier).state = home;

      final result = ToolResult(
        toolName: tool,
        status: ToolExecutionStatus.success,
        data: const {
          'taskId': 12,
          'title': '整理出差日程',
          'queued': true,
          'resultPreview': '已按 3 天行程整理航班与酒店',
        },
      );
      final savedMessage = ChatMessage(
        id: 75,
        role: MessageRole.assistant,
        text: '',
        contentType: MessageContentType.toolResult,
        payloadJson: result.toJson(),
      );
      Future<void> renderReceipt(ChatMessage source) async {
        await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(body: Builder(builder: (context) {
              return const AssistantTaskToolUiRenderer()
                  .buildResult(context, result: result, sourceMessage: source)!;
            })),
          ),
        ));
        // Running receipts intentionally keep painting between service updates.
        await tester.pump();
        await tester.pump();
      }

      await renderReceipt(savedMessage);
      expect(find.text('进行中'), findsOneWidget);
      expect(find.text('已按 3 天行程整理航班与酒店'), findsOneWidget);
      expect(
          tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
      container.read(status.notifier).state =
          AssistantTaskViewStatus.awaitingUser;
      await tester.pumpAndSettle();
      expect(find.text('待你处理'), findsOneWidget);
      expect(find.byType(ActionMark), findsNothing);
      expect(calls, isEmpty);
      container.read(status.notifier).state = AssistantTaskViewStatus.completed;
      await tester.pumpAndSettle();
      expect(find.text('已完成'), findsOneWidget);
      await tester.tap(find.text(_task.title));
      await tester.pumpAndSettle();
      expect(calls, [_task.id]);

      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: 1, title: 'Other conversation');
      await tester.pumpAndSettle();
      expect(
          tester.widget<AssistantTaskRow>(find.byType(AssistantTaskRow)).onTap,
          isNull);

      container.read(currentGroupProvider.notifier).state = home;
      await renderReceipt(savedMessage.copyWith(payloadJson: {
        ...savedMessage.payloadJson!,
        'toolName': _taskTools.singleWhere((other) => other != tool),
      }));
      expect(
          tester.widget<AssistantTaskRow>(find.byType(AssistantTaskRow)).onTap,
          isNull);
      expect(calls, [_task.id]);
      expect(tester.takeException(), isNull);
    });
  }
}

class _ServiceStub extends ChangeNotifier implements AssistantTaskService {
  _ServiceStub({this.workerGroupIds = const {}});

  final Set<int> workerGroupIds;

  @override
  bool isWorkerGroup(int groupId) => workerGroupIds.contains(groupId);

  @override
  VoidCallback registerCancellationHooks({
    void Function({
      required int groupId,
      required int turnId,
      ChatMessage? updatedCard,
    })? onSuspendedTurnCancelled,
    void Function({
      required int groupId,
      required int requestId,
    })? onQueuedRequestCancelled,
  }) =>
      () {};

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NavigatorStub extends AssistantTaskNavigator {
  _NavigatorStub(super.ref, this.select);

  final bool Function(int?) select;

  @override
  Future<bool> openHome() async => select(null);

  @override
  Future<bool> openTask(int taskId) async => select(taskId);
}
