import 'dart:async';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/pages/personal_tasks_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _add = ValueKey('personal-tasks-add');
const _title = ValueKey('personal-task-title');
const _prompt = ValueKey('personal-task-prompt');
const _date = ValueKey('personal-task-date');
const _time = ValueKey('personal-task-time');
const _submit = ValueKey('personal-task-submit');
const _cancel = ValueKey('personal-task-cancel');
const _openResult = ValueKey('personal-task-open-result');

void main() {
  testWidgets('needs a date and time before scheduling', (tester) async {
    final tasks = <PersonalTask>[];
    var attempts = 0;
    DateTime? expectedRunAt;

    await _open(
      tester,
      load: () async => tasks.toList(),
      schedule: ({
        required title,
        required prompt,
        required runAt,
        required recurrence,
      }) async {
        attempts++;
        expect(title, '整理资料');
        expect(prompt, '  写三条笔记\n保留原始段落  ');
        expect(runAt, expectedRunAt);
        expect(recurrence, PersonalTaskRecurrence.daily);
        final task = _task(
          1,
          title,
          PersonalTaskStatus.planned,
          runAt,
          prompt: prompt,
          recurrence: recurrence,
        );
        tasks.add(task);
        return task;
      },
    );
    await tester.tap(find.byKey(_add));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('执行模型'), findsNothing);
    await tester.enterText(find.byKey(_title), ' 整理资料 ');
    await tester.enterText(find.byKey(_prompt), '  写三条笔记\n保留原始段落  ');
    await _tapAndSettle(tester, find.text('每天'));
    await tester.tap(find.byKey(_submit));
    await tester.pumpAndSettle();
    expect(find.text('请选择执行日期和时间。'), findsOneWidget);
    expect(attempts, 0);

    final date = await _chooseDate(tester);
    await tester.tap(find.byKey(_submit));
    await tester.pumpAndSettle();
    expect(attempts, 0);
    final time = await _chooseTime(tester);
    expectedRunAt =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);

    await tester.tap(find.byKey(_submit));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.text('个人任务'), findsOneWidget);
    expect(find.text('之后'), findsOneWidget);
    expect(find.text('整理资料'), findsOneWidget);
    expect(find.text('每天'), findsOneWidget);
  });

  testWidgets('a failed schedule preserves fields and each submit runs once',
      (tester) async {
    final saving = Completer<PersonalTask>();
    var attempts = 0;
    await _open(tester,
        schedule: ({
          required title,
          required prompt,
          required runAt,
          required recurrence,
        }) {
      attempts++;
      expect(title, '计划名称');
      expect(prompt, '计划正文');
      expect(recurrence, PersonalTaskRecurrence.once);
      return saving.future;
    });
    await _tapAndSettle(tester, find.byKey(_add));
    await tester.enterText(find.byKey(_title), '计划名称');
    await tester.enterText(find.byKey(_prompt), '计划正文');
    await _chooseDate(tester);
    await _chooseTime(tester);

    await tester.tap(find.byKey(_submit));
    await tester.tap(find.byKey(_submit));
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNull);
    expect(find.text('正在安排'), findsOneWidget);
    expect(attempts, 1);
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    expect(find.byKey(_submit), findsOneWidget);

    saving.completeError(StateError('temporary failure'));
    await tester.pumpAndSettle();
    expect(find.text('未能安排任务，请重试。'), findsOneWidget);
    expect(find.text('计划名称'), findsOneWidget);
    expect(find.text('计划正文'), findsOneWidget);
    expect(find.text('选择日期'), findsNothing);
    expect(find.text('选择时间'), findsNothing);
    expect(_submitButton(tester).onPressed, isNotNull);
  });

  testWidgets('cancels the visible plan version and reflects durable status',
      (tester) async {
    final now = DateTime.now();
    var task = _task(4, '稍后整理', PersonalTaskStatus.planned, now, revision: 7);
    var requests = 0;
    await _open(
      tester,
      load: () async => [task],
      cancel: (selected) async {
        requests++;
        expect(selected.id, 4);
        expect(selected.revision, 7);
        task = _task(4, '稍后整理', PersonalTaskStatus.cancelled, now, revision: 7);
      },
    );
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-4')));
    expect(find.byKey(_openResult), findsNothing);
    await _tapAndSettle(tester, find.byKey(_cancel));
    expect(requests, 1);
    expect(find.text('已取消'), findsOneWidget);
    expect(find.byKey(_cancel), findsNothing);
    await _tapAndSettle(tester, find.byTooltip('返回'));
    expect(find.text('个人任务'), findsOneWidget);
    expect(find.text('已取消'), findsOneWidget);
  });

  testWidgets('expired tasks show the window and results open the saved group',
      (tester) async {
    final now = DateTime.now();
    final expired = _task(8, '错过的计划', PersonalTaskStatus.expired,
        now.subtract(const Duration(days: 1)));
    final completed = _task(11, '完成的计划', PersonalTaskStatus.completed, now,
        resultGroupId: 173);
    final openedGroups = <int>[];
    await _open(tester,
        load: () async => [expired, completed],
        openResult: (id) async => openedGroups.add(id));
    expect(find.text('过往'), findsOneWidget);
    expect(find.text('已过期'), findsOneWidget);
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-8')));
    expect(find.text('已过期'), findsOneWidget);
    expect(find.textContaining('执行窗口截止'), findsOneWidget);
    expect(find.byKey(_cancel), findsNothing);
    expect(find.byKey(_openResult), findsNothing);
    await _tapAndSettle(tester, find.byTooltip('返回'));
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-11')));
    await _tapAndSettle(tester, find.byKey(_openResult));
    expect(openedGroups, [173]);
  });

  testWidgets('visible active task follows saved status and opens its result',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final now = DateTime.now();
    var task = _task(19, '回顾资料', PersonalTaskStatus.planned, now);
    var reads = 0;
    var loads = 0;
    final openedGroups = <int>[];
    await _open(
      tester,
      load: () async {
        loads++;
        return [task];
      },
      readStatuses: () async {
        reads++;
        return [task];
      },
      openResult: (id) async => openedGroups.add(id),
    );
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-19')));
    expect(find.text('已安排'), findsOneWidget);
    expect(find.byKey(_openResult), findsNothing);
    final navigator = Navigator.of(tester.element(find.byKey(_cancel)));

    task = _task(19, '回顾资料', PersonalTaskStatus.running, now);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(reads, 1);
    expect(loads, 1);
    expect(find.text('执行中'), findsOneWidget);
    final activity = find.byType(ActionMark);
    expect(tester.widget<ActionMark>(activity).running, isTrue);
    expect(find.byKey(_cancel), findsNothing);
    expect(find.byKey(_openResult), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 6));
    expect(reads, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(loads, 2);

    unawaited(navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    task = _task(19, '回顾资料', PersonalTaskStatus.completed, now,
        resultGroupId: 173);
    await tester.pump(const Duration(seconds: 6));
    expect(reads, 1);
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(loads, 2);
    expect(find.text('已完成'), findsOneWidget);
    expect(activity, findsNothing);
    final result = find.byKey(_openResult);
    expect(tester.getTopLeft(result).dy,
        lessThan(tester.getTopLeft(find.text('任务内容')).dy));
    await _tapAndSettle(tester, result);
    expect(openedGroups, [173]);
    await tester.pump(const Duration(seconds: 6));
    expect(reads, 2);
  });

  testWidgets(
      'recurring task with prior result shows recurrence badge, result action and cancel',
      (tester) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final recurring = _task(
      25,
      '每日早报',
      PersonalTaskStatus.planned,
      tomorrow,
      revision: 2,
      resultGroupId: 205,
      recurrence: PersonalTaskRecurrence.weekdays,
    );
    final opened = <int>[];
    await _open(
      tester,
      load: () async => [recurring],
      openResult: (id) async => opened.add(id),
    );
    expect(find.text('工作日'), findsOneWidget);
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-25')));
    expect(find.text('工作日'), findsOneWidget);
    expect(find.byKey(_openResult), findsOneWidget);
    expect(find.byKey(_cancel), findsOneWidget);
    await _tapAndSettle(tester, find.byKey(_openResult));
    expect(opened, [205]);
  });

  testWidgets(
      'surfaces missed recurring window notice and triggers explicit catch-up',
      (tester) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    var current = _task(
      26,
      '每日早报',
      PersonalTaskStatus.planned,
      tomorrow,
      revision: 3,
      recurrence: PersonalTaskRecurrence.daily,
      failureCode: 'window_missed',
    );
    final caughtUp = <int>[];
    await _open(
      tester,
      load: () async => [current],
      runCatchUp: (task) async {
        caughtUp.add(task.id);
        current = _task(
          task.id,
          task.title,
          PersonalTaskStatus.planned,
          tomorrow,
          revision: task.revision,
          recurrence: task.recurrence,
        );
        return _task(
          99,
          '${task.title}（补跑）',
          PersonalTaskStatus.planned,
          DateTime.now(),
        );
      },
    );

    expect(find.textContaining('上次错过执行窗口'), findsOneWidget);
    await _tapAndSettle(tester, find.byKey(const ValueKey('personal-task-26')));
    expect(
        find.byKey(const ValueKey('personal-task-failure-note')), findsOneWidget);
    final catchUpButton = find.byKey(const ValueKey('personal-task-catch-up'));
    expect(catchUpButton, findsOneWidget);

    await _tapAndSettle(tester, catchUpButton);
    expect(caughtUp, [26]);
    expect(find.byKey(const ValueKey('personal-task-failure-note')),
        findsNothing);
    expect(find.byKey(const ValueKey('personal-task-catch-up')), findsNothing);
  });
}

Future<void> _open(
  WidgetTester tester, {
  Future<List<PersonalTask>> Function()? load,
  Future<List<PersonalTask>> Function()? readStatuses,
  PersonalTaskSchedule? schedule,
  Future<void> Function(PersonalTask)? cancel,
  Future<void> Function(int)? openResult,
  Future<PersonalTask> Function(PersonalTask)? runCatchUp,
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: PersonalTasksPage(
      load: load ?? () async => [],
      readStatuses: readStatuses ?? load ?? () async => [],
      schedule: schedule ??
          ({
            required title,
            required prompt,
            required runAt,
            required recurrence,
          }) async =>
              fail('Unexpected schedule'),
      cancel: cancel ?? (_) async => fail('Unexpected cancel'),
      openResult: openResult ?? (_) async => fail('Unexpected result open'),
      runCatchUp: runCatchUp,
    ),
  ));
  await tester.pumpAndSettle();
}

FilledButton _submitButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(_submit));

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<DateTime> _chooseDate(WidgetTester tester) async {
  final now = DateTime.now();
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  await _tapAndSettle(tester, find.byKey(_date));
  final dialog = find.byType(DatePickerDialog);
  final localizations = MaterialLocalizations.of(tester.element(dialog));
  await _tapAndSettle(
      tester, find.byTooltip(localizations.inputDateModeButtonLabel));
  await tester.enterText(
    find.descendant(of: dialog, matching: find.byType(TextField)),
    localizations.formatCompactDate(tomorrow),
  );
  await _tapAndSettle(tester, find.text('确定日期'));
  expect(dialog, findsNothing);
  return tomorrow;
}

Future<TimeOfDay> _chooseTime(WidgetTester tester) async {
  await _tapAndSettle(tester, find.byKey(_time));
  final dialog = find.byType(TimePickerDialog);
  final selected = tester.widget<TimePickerDialog>(dialog).initialTime;
  await _tapAndSettle(tester, find.text('确定时间'));
  expect(dialog, findsNothing);
  return selected;
}

PersonalTask _task(
  int id,
  String title,
  PersonalTaskStatus status,
  DateTime runAt, {
  int revision = 1,
  int? resultGroupId,
  String prompt = '整理输入文字。',
  PersonalTaskRecurrence recurrence = PersonalTaskRecurrence.once,
  String? failureCode,
}) =>
    PersonalTask(
      id: id,
      revision: revision,
      title: title,
      prompt: prompt,
      model: const TurnModelBinding(
        providerId: 'test-provider',
        modelId: 'test-model',
        style: ApiStyle.chatCompletions,
        endpoint: 'test-endpoint',
      ),
      runAt: runAt,
      expiresAt: runAt.add(PersonalTaskService.executionWindowFor(recurrence)),
      enqueuedAt: runAt.subtract(const Duration(minutes: 1)),
      status: status,
      recurrence: recurrence,
      resultGroupId: resultGroupId,
      failureCode: failureCode,
    );
