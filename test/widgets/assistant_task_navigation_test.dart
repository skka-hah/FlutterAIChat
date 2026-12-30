import 'dart:async';

import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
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
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(preferences)),
      assistantTaskServiceProvider.overrideWith((ref) => _ServiceStub()),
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
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsOneWidget);
    final homeButton = find.byKey(const ValueKey('drawer-assistant-home'));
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
    await tester.tap(find.text('已完成'));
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
        data: const {'taskId': 12, 'title': '整理出差日程', 'queued': true},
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
