import 'dart:async';

import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/assistant_settings_sheet.dart';
import 'package:ai_chat/widgets/assistant_tasks_panel.dart';
import 'package:ai_chat/widgets/chat_top_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

AssistantTask _makeTask(int id, int groupId, String title) => AssistantTask(
      id: id,
      assistantGroupId: 2,
      groupId: groupId,
      title: title,
      requestState: AssistantTaskRequestState.dispatched,
      latestRequestId: id,
      latestPrompt: title,
    );

void main() {
  testWidgets(
      'task panel filters tasks by status and handles empty filter resets',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final tasks = [
      AssistantTaskView(
        task: _makeTask(1, 11, '排队中的调研'),
        status: AssistantTaskViewStatus.queued,
      ),
      AssistantTaskView(
        task: _makeTask(2, 12, '执行中的分析'),
        status: AssistantTaskViewStatus.running,
      ),
      AssistantTaskView(
        task: _makeTask(3, 13, '已完成的报告'),
        status: AssistantTaskViewStatus.completed,
      ),
      AssistantTaskView(
        task: _makeTask(4, 14, '已中断的整理'),
        status: AssistantTaskViewStatus.interrupted,
      ),
    ];

    await tester.pumpWidget(ProviderScope(
      overrides: [
        assistantTasksProvider.overrideWith((ref) async => tasks),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAssistantTasksPanel(context),
              child: const Text('打开任务'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final filterBar = find.byKey(const ValueKey('assistant-task-filter'));
    expect(filterBar, findsOneWidget);
    expect(find.text('排队中的调研'), findsOneWidget);
    expect(find.text('执行中的分析'), findsOneWidget);
    expect(find.text('已完成的报告'), findsOneWidget);
    expect(find.text('已中断的整理'), findsOneWidget);

    await tester.tap(find.descendant(of: filterBar, matching: find.text('进行中')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('排队中的调研'), findsOneWidget);
    expect(find.text('执行中的分析'), findsOneWidget);
    expect(find.text('已完成的报告'), findsNothing);
    expect(find.text('已中断的整理'), findsNothing);

    await tester.tap(find.descendant(of: filterBar, matching: find.text('待处理')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('暂无待处理的任务'), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-task-filter-reset')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('assistant-task-filter-reset')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已完成的报告'), findsOneWidget);

    await tester.tap(find.descendant(of: filterBar, matching: find.text('已完成')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已完成的报告'), findsOneWidget);
    expect(find.text('已中断的整理'), findsOneWidget);
    expect(find.text('排队中的调研'), findsNothing);
    expect(find.text('执行中的分析'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'task panel stop button cancels live run without triggering row navigation',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final runManager = AgentRunManager();
    final runCompleter = Completer<AgentRunOutcome>();
    final run = runManager.start(
      groupId: 21,
      execute: (activeRun) async {
        await Future.any([
          activeRun.cancellationRequested,
          runCompleter.future,
        ]);
        return AgentRunOutcome.cancelled;
      },
    )!;
    addTearDown(() {
      if (!runCompleter.isCompleted) {
        runCompleter.complete(AgentRunOutcome.completed);
      }
    });

    final selected = <int?>[];
    final task = _makeTask(7, 21, '深度整理会议纪要');
    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentRunManagerProvider.overrideWithValue(runManager),
        assistantTasksProvider.overrideWith((ref) async => [
              AssistantTaskView(
                task: task,
                status: AssistantTaskViewStatus.running,
              ),
            ]),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  selected.add(await showAssistantTasksPanel(context)),
              child: const Text('打开任务'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final stopButton = find.byKey(const ValueKey('assistant-task-stop-button'));
    expect(stopButton, findsOneWidget);
    expect(tester.getSize(stopButton).shortestSide, greaterThanOrEqualTo(44));
    expect(run.isCancellationRequested, isFalse);

    await tester.tap(stopButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(run.isCancellationRequested, isTrue);
    // Stopping must not navigate away or pop the panel with the task ID.
    expect(selected, isEmpty);
    expect(find.text('已交办的任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AssistantTaskRow renders resultPreview and keeps stop/retry hit targets separate',
      (tester) async {
    var opened = 0;
    var stopped = 0;
    var retried = 0;

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Column(
          children: [
            AssistantTaskRow(
              title: '运行中任务',
              status: AssistantTaskViewStatus.running,
              resultPreview: '正在比对 5 篇论文的方法差异',
              onTap: () => opened++,
              onStop: () => stopped++,
            ),
            AssistantTaskRow(
              title: '失败任务',
              status: AssistantTaskViewStatus.failed,
              resultPreview: '上次请求超时，可重试继续',
              onTap: () => opened++,
              onRetry: () => retried++,
            ),
          ],
        ),
      ),
    ));

    expect(find.text('正在比对 5 篇论文的方法差异'), findsOneWidget);
    expect(find.text('上次请求超时，可重试继续'), findsOneWidget);

    final stopBtn = find.byKey(const ValueKey('assistant-task-stop-button'));
    final retryBtn = find.byKey(const ValueKey('assistant-task-retry-button'));
    expect(tester.getSize(stopBtn).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.getSize(retryBtn).shortestSide, greaterThanOrEqualTo(44));

    await tester.tap(stopBtn);
    await tester.pump();
    expect(stopped, 1);
    expect(opened, 0);

    await tester.tap(retryBtn);
    await tester.pump();
    expect(retried, 1);
    expect(opened, 0);

    await tester.tap(find.text('运行中任务'));
    await tester.pump();
    expect(opened, 1);
    expect(stopped, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'XiaoBan top bar shows 1-tap Activity button with live urgency badge and opens tasks/hub',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final task = _makeTask(15, 31, '调研竞品');
    final taskListState = StateProvider<List<AssistantTaskView>>((ref) => [
          AssistantTaskView(
            task: task,
            status: AssistantTaskViewStatus.running,
          ),
        ]);
    final navigatedIds = <int?>[];
    final store = _ProfileFixture();
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(preferences)),
      assistantHomeGroupIdProvider.overrideWithValue(2),
      assistantTasksProvider
          .overrideWith((ref) async => ref.watch(taskListState)),
      assistantCapabilitiesSummaryProvider.overrideWith(
        (ref) async => (
          connectedMcpCount: 1,
          enabledSkillCount: 2,
          calendarAvailable: true,
        ),
      ),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '个人助手');

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ChatTopNavigation(
              scrollController: scrollController,
              onMenuPressed: () {},
              onAssistantTasksPressed: () async {
                navigatedIds.add(await showAssistantTasksPanel(context));
              },
              onAssistantSettingsPressed: () async {
                navigatedIds.add(await showAssistantSettingsSheet(
                  context,
                  store: store,
                  canWrite: () => true,
                ));
              },
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final tasksButton =
        find.byKey(const ValueKey('header-assistant-tasks-button'));
    final badge = find.byKey(const ValueKey('header-assistant-tasks-badge'));
    expect(tasksButton, findsOneWidget);
    expect(tester.getSize(tasksButton).shortestSide, greaterThanOrEqualTo(44));
    expect(badge, findsOneWidget);
    expect(find.descendant(of: badge, matching: find.text('1')), findsOneWidget);

    final spec = AppThemeSpec.of(tester.element(badge));
    Color badgeColor() =>
        (tester.widget<AnimatedContainer>(badge).decoration as BoxDecoration)
            .color!;
    expect(badgeColor(), spec.workflowRunning);

    // Emphasize awaitingUser with warning color.
    container.read(taskListState.notifier).state = [
      AssistantTaskView(
        task: task,
        status: AssistantTaskViewStatus.awaitingUser,
      ),
    ];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(badgeColor(), spec.workflowWarning);

    // Settings hub shows active count badge + Capabilities & Memory section.
    await tester
        .tap(find.byKey(const ValueKey('header-assistant-settings-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-settings-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-settings-personality')),
        findsOneWidget);
    expect(find.text('能力与记忆'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('assistant-settings-tasks')),
        matching: find.text('1 项待处理'),
      ),
      findsOneWidget,
    );
    expect(
        find.byKey(const ValueKey('assistant-settings-memory')), findsOneWidget);
    final capabilities =
        find.byKey(const ValueKey('assistant-settings-capabilities'));
    expect(capabilities, findsOneWidget);
    expect(
      find.descendant(
        of: capabilities,
        matching: find.text('MCP 1 已连接 · Skills 2 个 · 日历可用'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 1-tap Activity button opens task panel and returns chosen task ID.
    await tester.tap(tasksButton);
    await tester.pumpAndSettle();
    expect(find.text('已交办的任务'), findsOneWidget);
    await tester.tap(find.text('调研竞品'));
    await tester.pumpAndSettle();
    expect(navigatedIds, [null, task.id]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'task panel renders resultPreview and wires cancel + retry via AssistantTaskService',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final fakeService = _FakeAssistantTaskService();
    final tasks = [
      AssistantTaskView(
        task: _makeTask(31, 131, '竞品调研结论'),
        status: AssistantTaskViewStatus.completed,
        resultPreview: '已完成 3 款产品的定价与核心能力对比。',
      ),
      AssistantTaskView(
        task: _makeTask(32, 132, '待确认的调研'),
        status: AssistantTaskViewStatus.awaitingUser,
      ),
      AssistantTaskView(
        task: _makeTask(33, 133, '已中断的整理'),
        status: AssistantTaskViewStatus.interrupted,
        resultPreview: '网络中断，未能完成整理。',
      ),
    ];

    await tester.pumpWidget(ProviderScope(
      overrides: [
        assistantTaskServiceProvider.overrideWith((ref) => fakeService),
        assistantTasksProvider.overrideWith((ref) async => tasks),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAssistantTasksPanel(context),
              child: const Text('打开任务'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开任务'));
    await tester.pumpAndSettle();

    expect(find.text('已完成 3 款产品的定价与核心能力对比。'), findsOneWidget);
    expect(find.text('网络中断，未能完成整理。'), findsOneWidget);

    final stopButton = find.descendant(
      of: find.byKey(const ValueKey(('assistant-task', 32))),
      matching: find.byKey(const ValueKey('assistant-task-stop-button')),
    );
    final retryButton = find.descendant(
      of: find.byKey(const ValueKey(('assistant-task', 33))),
      matching: find.byKey(const ValueKey('assistant-task-retry-button')),
    );
    expect(stopButton, findsOneWidget);
    expect(retryButton, findsOneWidget);

    await tester.tap(stopButton);
    await tester.pumpAndSettle();
    expect(fakeService.cancelledIds, [32]);

    await tester.tap(retryButton);
    await tester.pumpAndSettle();
    expect(fakeService.retriedIds, [33]);
    expect(tester.takeException(), isNull);
  });
}

class _FakeAssistantTaskService extends ChangeNotifier
    implements AssistantTaskService {
  final cancelledIds = <int>[];
  final retriedIds = <int>[];

  @override
  Future<bool> cancelTask(int taskId) async {
    cancelledIds.add(taskId);
    return true;
  }

  @override
  Future<bool> retryTask(int taskId) async {
    retriedIds.add(taskId);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProfileFixture extends AssistantProfileStore {
  @override
  Future<AssistantProfile> read() async =>
      const AssistantProfile(text: '简洁直接。', revision: 'v1');

  @override
  Future<AssistantProfile> save(
    String text, {
    required String expectedRevision,
    bool Function()? canWrite,
  }) async =>
      AssistantProfile(text: text, revision: 'v2');
}
