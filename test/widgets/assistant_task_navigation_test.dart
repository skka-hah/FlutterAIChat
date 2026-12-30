import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_tasks_panel.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/tool_renderers/assistant_task_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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
    final container = ProviderContainer(overrides: [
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
    expect(find.text('个人助手'), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer-chat-2')), findsNothing);
    expect(find.byKey(const ValueKey('drawer-chat-3')), findsOneWidget);
    final homeButton = find.byKey(const ValueKey('drawer-assistant-home'));
    expect(tester.getSize(homeButton).height, greaterThanOrEqualTo(44));
    expect(tester.getSemantics(find.text('个人助手')),
        containsSemantics(isSelected: false));
    await tester.tap(homeButton);
    await tester.pumpAndSettle();
    expect(container.read(currentGroupProvider)?.id, home.id);
    expect(scaffold.currentState!.isDrawerOpen, isFalse);

    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('个人助手')),
        containsSemantics(isSelected: true));
    expect(find.byKey(const ValueKey('drawer-assistant-tasks')), findsNothing);
    expect(tester.takeException(), isNull);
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
        await tester.pumpAndSettle();
      }

      await renderReceipt(savedMessage);
      expect(find.text('进行中'), findsOneWidget);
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
