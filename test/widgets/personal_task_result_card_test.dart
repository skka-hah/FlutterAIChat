import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/personal_task_chat_delivery_provider.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_blocks/user_anchor_bubble.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _groupId = 1;
const _turnId = 3;
const _taskId = 7;
const _stepId = 9;
const _cardKey = ValueKey(('personal-task-card', _taskId));
const _titleKey = ValueKey('personal-task-title');
const _promptKey = ValueKey('personal-task-prompt');
const _saveKey = ValueKey('personal-task-save');
void main() {
  testWidgets('chat delivers separate read-only receipts and edits one task',
      (tester) async {
    final service = _TaskService();
    await _mount(tester, service, secondTask: true);
    final card = find.byKey(_cardKey);
    final second =
        find.byKey(const ValueKey(('personal-task-card', _taskId + 1)));
    expect(card, findsOneWidget);
    expect(second, findsOneWidget);
    expect(find.text('确认安排'), findsNothing);
    expect(find.textContaining('执行模型'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('整理笔记'), findsOneWidget);

    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.textContaining('执行模型'), findsNothing);
    final prompt = find.byKey(_promptKey);
    final title = find.byKey(_titleKey);
    final save = find.byKey(_saveKey);
    expect(
        tester.widget<TextField>(prompt).controller!.text, service.task.prompt);
    expect(tester.getTopLeft(prompt).dy, lessThan(tester.getTopLeft(title).dy));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.byKey(const ValueKey('personal-task-date')), findsOneWidget);
    final time = find.byKey(const ValueKey('personal-task-time'));
    expect(time, findsOneWidget);
    await tester.tap(time);
    await tester.pumpAndSettle();
    final picker = find.byType(TimePickerDialog);
    final timeFields = find.descendant(
      of: picker,
      matching: find.byType(TextFormField),
    );
    await tester.enterText(timeFields.at(0), '14');
    await tester.enterText(timeFields.at(1), '37');
    await tester.tap(find.text('确定时间'));
    await tester.pumpAndSettle();
    expect(find.text('14:37'), findsOneWidget);
    expect(service.writes, 0);
    await tester.enterText(prompt, '未保存的改动');
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(service.writes, 0);

    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(prompt).controller!.text, service.task.prompt);
    expect(find.text('14:37'), findsNothing);
    await tester.enterText(title, '更新后的任务');
    await tester.enterText(prompt, '  整理会议纪要并发送提纲。\n补充背景。  ');
    await tester.ensureVisible(find.text('每天'));
    await tester.tap(find.text('每天'));
    await tester.pumpAndSettle();
    service.gate = Completer<void>();
    await tester.pump();
    final button = tester.getCenter(save);
    await tester.tapAt(button);
    await tester.pump();
    await tester.tapAt(button);
    expect(service.attempts, 1);
    service.gate!.complete();
    await tester.pumpAndSettle();
    expect(service.writes, 1);
    expect(service.task.title, '更新后的任务');
    expect(service.task.prompt, '  整理会议纪要并发送提纲。\n补充背景。  ');
    expect(service.task.recurrence, PersonalTaskRecurrence.daily);
    expect(service.task.revision, 2);
    expect(find.text('更新后的任务'), findsOneWidget);
    expect(find.text('每天'), findsOneWidget);
    expect(find.text('另一个任务'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets(
      'scheduled chat turn labels its origin and copies the original input',
      (tester) async {
    final service = _TaskService(status: PersonalTaskStatus.completed);
    await _mount(tester, service, appendResult: true);
    final label = '个人任务 · ${service.task.title}';
    final appMessage =
        find.widgetWithText(UserAnchorBubble, service.task.prompt);
    expect(appMessage, findsOneWidget);
    expect(find.descendant(of: appMessage, matching: find.text(label)),
        findsOneWidget);
    expect(
        find.descendant(
          of: find.widgetWithText(UserAnchorBubble, '安排个人任务'),
          matching: find.textContaining('个人任务 ·'),
        ),
        findsNothing);
    expect(find.text('这是已执行的任务结果。'), findsOneWidget);

    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.longPress(find.text(service.task.prompt));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied, service.task.prompt);
  });

  testWidgets('completed tasks open full details without editing controls',
      (tester) async {
    final service = _TaskService(status: PersonalTaskStatus.completed);
    await _mount(tester, service);
    await tester.tap(find.byKey(_cardKey));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(SelectableText, service.task.prompt),
        findsOneWidget);
    expect(find.textContaining('已完成'), findsWidgets);
    expect(find.textContaining('执行模型'), findsNothing);
    expect(find.byKey(_saveKey), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(service.writes, 0);
  });

  testWidgets('publication refreshes only the matching mounted receipt',
      (tester) async {
    final service = _TaskService();
    final container = await _mount(tester, service, secondTask: true);
    Finder status(String label) => find.descendant(
        of: find.byKey(_cardKey), matching: find.textContaining(label));
    expect(status('已安排'), findsOneWidget);
    final otherReads = service.reads[_taskId + 1];
    expect(otherReads, greaterThan(0));
    service.task = _TaskService(status: PersonalTaskStatus.completed).task;

    container.read(personalTaskPublishedTurnProvider(_taskId).notifier).state =
        11;
    await tester.pumpAndSettle();

    expect(status('已完成'), findsOneWidget);
    expect(status('已安排'), findsNothing);
    expect(service.reads[_taskId + 1], otherReads);
  });

  testWidgets('a task claimed during editing changes to read-only details',
      (tester) async {
    final service = _TaskService();
    await _mount(tester, service);
    await tester.tap(find.byKey(_cardKey));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(_promptKey), '无法覆盖已开始的任务');
    await tester.pump();

    final task = service.task;
    service.task = PersonalTask(
      id: task.id,
      revision: task.revision,
      title: task.title,
      prompt: task.prompt,
      originGroupId: _groupId,
      fromChat: true,
      runAt: task.runAt,
      expiresAt: task.expiresAt,
      status: PersonalTaskStatus.running,
      enqueuedAt: task.enqueuedAt,
    );
    await tester.tap(find.byKey(_saveKey));
    await tester.pumpAndSettle();

    expect(service.attempts, 1);
    expect(service.writes, 0);
    expect(find.widgetWithText(SelectableText, task.prompt), findsOneWidget);
    expect(find.textContaining('执行中'), findsWidgets);
    expect(find.byKey(_saveKey), findsNothing);
  });

  for (final spec in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
    testWidgets(
        '${spec.displayName} task text keeps contrast and Save stays visible with the keyboard',
        (tester) async {
      final service = _TaskService();
      await _mount(tester, service, spec: spec);
      final card = find.byKey(_cardKey);
      final meta = find.descendant(
        of: card,
        matching: find.textContaining('已安排'),
      );
      final title = find.descendant(
        of: card,
        matching: find.text('整理笔记'),
      );
      for (final text in [meta, title]) {
        final foreground = tester.widget<Text>(text).style!.color!;
        expect(_contrast(foreground, spec.structuredSurface),
            greaterThanOrEqualTo(4.5));
      }
      await tester.tap(card);
      await tester.pumpAndSettle();
      final prompt = find.byKey(_promptKey);
      final field = tester.widget<TextField>(prompt);
      final theme = Theme.of(tester.element(prompt));
      expect(
        _contrast(field.style!.color!, theme.inputDecorationTheme.fillColor!),
        greaterThanOrEqualTo(4.5),
      );
      final planLabel = tester.widget<Text>(find.text('计划开始 · 本机时间'));
      expect(
        _contrast(
            planLabel.style!.color!, theme.bottomSheetTheme.backgroundColor!),
        greaterThanOrEqualTo(4.5),
      );

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.enterText(prompt, List.filled(25, '整理笔记并提炼问题。').join('\n'));
      await tester.pumpAndSettle();
      final save = find.byKey(_saveKey);
      expect(tester.getBottomRight(save).dy, lessThanOrEqualTo(544));
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(service.writes, 1);
    });
  }

  testWidgets('conversation switch invalidates an in-flight task edit',
      (tester) async {
    final service = _TaskService()..gate = Completer<void>();
    final container = await _mount(tester, service);
    await tester.tap(find.byKey(_cardKey));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(_promptKey), '不会被另一个会话保存');
    await tester.pump();
    await tester.tap(find.byKey(_saveKey));
    await tester.pump();
    expect(service.attempts, 1);

    final selected = container.read(currentGroupProvider.notifier);
    selected.state = ChatGroup(id: 2, title: '切换后的对话');
    selected.state = ChatGroup(id: _groupId, title: '原对话');
    service.gate!.complete();
    await tester.pumpAndSettle();

    expect(service.writes, 0);
    expect(find.text('当前对话无法打开这项任务。'), findsOneWidget);
    expect(find.byKey(_saveKey), findsNothing);
  });
}

Future<ProviderContainer> _mount(
  WidgetTester tester,
  _TaskService service, {
  bool secondTask = false,
  bool appendResult = false,
  AppThemeSpec? spec,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  final container = ProviderContainer(overrides: [
    hasMoreMessagesProvider.overrideWith((ref) => false),
    personalTaskChatServiceProvider.overrideWithValue(service),
  ]);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    container.dispose();
  });

  final timestamp = DateTime(2031, 4, 18, 10);
  ChatMessage result(int taskId, int stepId, String title) => ChatMessage(
        id: stepId,
        text: '个人任务已安排',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: timestamp.add(Duration(seconds: stepId)),
        contentType: MessageContentType.toolResult,
        payloadJson: {
          ...ToolResult(
            toolName: 'create_personal_task',
            providerCallId: 'call_$stepId',
            status: ToolExecutionStatus.success,
            summary: '个人任务已安排',
            data: {
              'taskId': taskId,
              'title': title,
              'runAt': service.task.runAt.toIso8601String(),
              'expiresAt': service.task.expiresAt.toIso8601String(),
              'scheduleStatus': 'scheduled',
            },
          ).toJson(),
          'agentTurnId': _turnId,
          'stepId': stepId,
        },
      );
  container.read(currentGroupProvider.notifier).state =
      ChatGroup(id: _groupId, title: '原对话');
  container.read(selectedMessagesNotifierProvider).setMessages([
    ChatMessage(
      id: 1,
      role: MessageRole.user,
      text: '安排个人任务',
      timestamp: timestamp,
      payloadJson: {'agentTurnId': _turnId},
    ),
    result(_taskId, _stepId, service.task.title),
    if (secondTask) result(_taskId + 1, _stepId + 1, '另一个任务'),
    if (appendResult) ...[
      ChatMessage(
        id: 21,
        role: MessageRole.user,
        text: service.task.prompt,
        timestamp: timestamp.add(const Duration(hours: 1)),
        status: MessageStatus.completed,
        payloadJson: {
          'agentTurnId': 11,
          'personalTaskId': _taskId,
          'personalTaskTitle': service.task.title,
        },
      ),
      ChatMessage(
        id: 22,
        role: MessageRole.assistant,
        text: '这是已执行的任务结果。',
        timestamp: timestamp.add(const Duration(hours: 1)),
        status: MessageStatus.completed,
        payloadJson: {'agentTurnId': 11, 'isFinalAnswer': true},
      ),
    ],
  ]);

  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AppTheme.fromSpec(spec ?? AppThemeSpec.claude()),
      home: const Scaffold(body: ChatMessageList()),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

class _TaskService extends Fake implements PersonalTaskService {
  _TaskService({PersonalTaskStatus status = PersonalTaskStatus.planned})
      : task = PersonalTask(
          id: _taskId,
          revision: 1,
          title: '整理笔记',
          prompt: '  读完后整理笔记。\n按章节列出问题。  ',
          originGroupId: _groupId,
          fromChat: true,
          runAt: DateTime(2031, 4, 18, 19, 20, 37).toUtc(),
          expiresAt: DateTime(2031, 4, 18, 19, 50, 37).toUtc(),
          status: status,
          enqueuedAt: DateTime(2031, 4, 18).toUtc(),
        );

  PersonalTask task;
  int writes = 0;
  int attempts = 0;
  final reads = <int, int>{};
  Completer<void>? gate;

  @override
  Future<PersonalTask?> loadChatTask({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
  }) async {
    reads.update(taskId, (count) => count + 1, ifAbsent: () => 1);
    return (groupId, taskId, turnId, stepId) ==
            (_groupId, _taskId, _turnId, _stepId)
        ? task
        : null;
  }

  @override
  Future<PersonalTask> editChatTask({
    required int groupId,
    required int taskId,
    required int turnId,
    required int stepId,
    required int revision,
    required PersonalTaskEdit edit,
    required bool Function() ownsConversation,
  }) async {
    attempts++;
    await gate?.future;
    if (!ownsConversation() || !task.canEdit) {
      throw PersonalTaskEditFailure.stale;
    }
    expect((groupId, taskId, turnId, stepId, revision),
        (_groupId, _taskId, _turnId, _stepId, task.revision));
    writes++;
    return task = PersonalTask(
      id: taskId,
      revision: revision + 1,
      title: edit.title,
      prompt: edit.prompt,
      originGroupId: _groupId,
      fromChat: true,
      runAt: edit.runAt,
      expiresAt: edit.runAt.add(PersonalTaskService.executionWindow),
      status: task.status,
      recurrence: edit.recurrence ?? task.recurrence,
      enqueuedAt: task.enqueuedAt,
    );
  }
}

double _contrast(Color dark, Color light) =>
    (light.computeLuminance() + .05) / (dark.computeLuminance() + .05);
