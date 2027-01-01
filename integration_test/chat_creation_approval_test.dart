import 'dart:async';
import 'dart:io';

import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/personal_task_chat_delivery_provider.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/personal_task_service.dart';
import 'package:ai_chat/services/personal_task_worker.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_skill_tool_handler.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/interaction/pending_decisions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../test/fixtures/personal_task_worker_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'chat schedules, edits and receives personal tasks and confirms Skill creation',
      (tester) async {
    final directory = await Directory.systemTemp.createTemp('chat-proposals-');
    addTearDown(() => directory.delete(recursive: true));
    final filename =
        'chat_proposals_${DateTime.now().microsecondsSinceEpoch}.db';
    final database = DatabaseHelper(databaseName: filename);
    final connection = await database.database;
    addTearDown(() async {
      await connection.close();
      await deleteDatabase(p.join(await getDatabasesPath(), filename));
    });
    final settings = await createPersonalTaskFixtureSettings();
    await settings.saveProvider(const LlmProviderConfig(
      id: 'task-chat-runtime',
      name: 'Task Chat Runtime',
      apiKey: 'fixture-only-chat-runtime',
      baseUrl: 'https://task-chat-runtime.invalid/v1/chat/completions',
      models: [
        LlmProviderModel(id: 'fixture-current', name: 'Fixture Current'),
      ],
    ));
    final preferences = await SharedPreferences.getInstance();
    final policy = ToolPolicyService(repository: settings);
    await policy.saveExecutionMode(ToolExecutionMode.conservative);
    await policy.trustTool(CreateSkillToolHandler.name);

    // Only the native enqueue acknowledgement is simulated. The persisted
    // records, conversation model resolution and writes use production code.
    const scheduler = MethodChannel('chat_creation_approval/scheduler');
    final scheduled = <Map<Object?, Object?>>[];
    final cancelled = <Map<Object?, Object?>>[];
    final firstSchedule = Completer<void>();
    final releaseFirstSchedule = Completer<void>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(scheduler,
        (call) async {
      final payload = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'cancel') {
        cancelled.add(payload);
        return null;
      }
      expect(call.method, 'schedule');
      scheduled.add(payload);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(scheduler, null));
    final tasks = PersonalTaskRepository(database);
    final taskService =
        PersonalTaskService(repository: tasks, channel: scheduler);
    final host = await buildRuntimeHostServices(
      isWeb: false,
      storage: database,
      settingsRepository: settings,
      appSupportDirectoryProvider: () async => directory,
      supportsPersonalTaskScheduling: true,
    );
    final skillRuntime = host.skillRuntimeService;
    final skillParser =
        ExplicitSkillInvocationParser(skillRuntimeService: skillRuntime);
    final proposed = <ModelTurnDecision>[];
    final model = PersonalTaskFixtureModel(
        respond: () => proposed.isEmpty
            ? PersonalTaskFixtureModel.terminal
            : proposed.removeAt(0));
    final toolExecutor = ToolExecutor(chatStorage: database);
    final turns = ChatTurnRepository(database);
    final steps = ChatTurnStepRepository(database);
    final events = ChatEventRepository(database);
    final installApprovals = <String>{};
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(database),
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider.overrideWithValue(settings),
      personalTaskChatServiceProvider.overrideWithValue(taskService),
      chatServiceProvider.overrideWithValue(ChatService(llm: model)),
      skillRuntimeServiceProvider.overrideWithValue(skillRuntime),
      turnHarnessFactoryProvider.overrideWith((ref) => (groupId) {
            final runs = ref.read(agentRunManagerProvider);
            final owner = runs.mainTurnForGroup(groupId);
            bool ownsExecution() =>
                owner?.phase == AgentRunPhase.running &&
                identical(runs.mainTurnForGroup(groupId), owner);
            final registry = buildDefaultToolRuntimeRegistry(
              toolExecutor: toolExecutor,
              skillRuntimeService: skillRuntime,
              appSettingsRepository: settings,
              createPersonalTaskHandler: CreatePersonalTaskToolHandler(
                ownsExecution: ownsExecution,
                schedule: ({
                  required title,
                  required prompt,
                  required runAt,
                  required recurrence,
                  required requestId,
                }) async {
                  final task = await taskService.schedule(
                    title: title,
                    prompt: prompt,
                    runAt: runAt,
                    recurrence: recurrence,
                    requestId: requestId,
                    canCreate: ownsExecution,
                  );
                  // Keep the first turn in flight without consuming the
                  // production deadline for a native acknowledgement.
                  if (!firstSchedule.isCompleted) {
                    firstSchedule.complete();
                    await releaseFirstSchedule.future;
                  }
                  return task;
                },
              ),
              createSkillHandler: CreateSkillToolHandler(
                installer: host.skillInstallerService,
                consumeApproval: (context) {
                  final callId = context.callId;
                  return ownsExecution() &&
                      identical(context.localAgentExecution?.run, owner) &&
                      callId != null &&
                      installApprovals.add(callId);
                },
              ),
            );
            return TurnHarness(
              explicitSkillParser: skillParser,
              sessionContextService: ref.read(sessionContextServiceProvider),
              plannerService: AgentPlannerService(
                llm: model,
                toolPolicyService: policy,
                availableTools: registry.getDefinitionsForPlatform('android'),
              ),
              turnRepository: turns,
              turnStepRepository: steps,
              eventRepository: events,
              transcriptBuilderService:
                  TranscriptBuilderService(eventRepository: events),
              turnVerifier: TurnVerifier(),
              toolCallService: ToolCallService(
                runtimeRegistry: registry,
                toolExecutor: toolExecutor,
                toolPolicyService: policy,
              ),
              chatStorage: database,
              followUpDispatchQueue:
                  ref.read(followUpDispatchQueueProvider(groupId)),
            );
          }),
    ]);
    addTearDown(container.dispose);
    final group = ChatGroup(title: '资料整理');
    final groupId = await database.insertGroup(group);
    final runtime = await container
        .read(sessionRuntimeConfigServiceProvider)
        .createDraftRuntime();
    await database
        .insertSessionRuntimeConfig(runtime.copyWith(groupId: groupId));
    container.read(currentGroupProvider.notifier).state =
        group.copyWith(id: groupId);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        runtime.copyWith(groupId: groupId);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
            body: Stack(children: [
          ChatMessageList(),
          Align(
              alignment: Alignment.bottomRight, child: PendingDecisionButton()),
          PendingDecisionPanel(),
        ])),
      ),
    ));
    await tester.pumpAndSettle();
    final controller = container.read(chatControllerProvider);

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      expect(finder.hitTestable(), findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    ModelTurnDecision call(String name, String id, Map<String, dynamic> args) =>
        ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: name,
              providerCallId: id,
              sequence: 0,
              arguments: args,
            ),
          ],
          assistantMessage: null,
          providerState: const {},
          isTerminal: false,
        );

    Future<int> propose(String input, String name, String callId,
        Map<String, dynamic> arguments, String approval,
        {required String skillId, bool slash = false}) async {
      final requestIndex = model.requests.length;
      if (!slash) {
        proposed.add(call('skill', '$callId-load', {'skill': skillId}));
      }
      proposed.add(call(name, callId, arguments));
      await controller.sendMessage(input);
      await tester.pumpAndSettle();
      if (find.text(approval).evaluate().isEmpty) {
        await tap(find.byKey(const ValueKey('pending-decision-button')));
      }
      expect(find.text(approval), findsOneWidget);
      expect(find.textContaining('始终允许'), findsNothing);
      final pending = container.read(activePendingToolConfirmationProvider)!;
      final turnId = pending.message.payloadJson!['agentTurnId'] as int;
      expect(pending.invocation.providerCallId, callId);
      expect((await turns.getTurn(turnId))?.status,
          ChatTurnStatus.awaitingToolConfirmation);
      final requests = model.requests.skip(requestIndex).toList();
      expect(requests, hasLength(slash ? 1 : 2));
      if (!slash) {
        expect(requests.first.tools, contains('skill'));
        expect(requests.first.tools, isNot(contains(name)));
        expect(
            requests.first.inputs.any((text) => text.contains('- $skillId:')),
            isTrue);
      }
      expect(requests.last.tools, contains(name));
      final transcript = await events.listEventsByTurn(turnId);
      expect(
          transcript.where((event) =>
              event.eventType == ChatEventType.toolExecutionStarted &&
              event.payloadJson?['toolName'] == name),
          isEmpty);
      return turnId;
    }

    Future<void> waitForDecision(int turnId, ChatTurnStatus status,
        {int? ownerGroupId}) async {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(deadline)) {
        final turn = await turns.getTurn(turnId);
        if (turn?.status == status &&
            container
                    .read(agentRunManagerProvider)
                    .mainTurnForGroup(ownerGroupId ?? groupId) ==
                null) {
          await tester.pumpAndSettle();
          return;
        }
        await tester.pump(const Duration(milliseconds: 25));
      }
      fail('Turn $turnId did not reach ${status.name}');
    }

    Future<ToolResult> toolResult(int turnId) async {
      final result = (await events.listEventsByTurn(turnId))
          .lastWhere((event) => event.eventType == ChatEventType.toolResult);
      return ToolResult.fromJson(result.payloadJson!);
    }

    const personalTaskTool = CreatePersonalTaskToolHandler.name;
    final registeredTaskSkill = (await skillRuntime.listInstalledSkills())
        .singleWhere((skill) => skill.id == personalTaskSkillId);
    expect(registeredTaskSkill.isPreinstalled, isTrue);
    final targetDay = DateTime.now().toUtc().add(const Duration(days: 2));
    final date = targetDay.toIso8601String().split('T').first;
    final fixedTimes = [
      DateTime.utc(targetDay.year, targetDay.month, targetDay.day, 0, 45),
      DateTime.utc(targetDay.year, targetDay.month, targetDay.day, 16, 20),
    ];
    const toolCallIds = ['task-0', 'task-1'];

    void prepareTaskBatch(String label, {bool startFirstNow = false}) {
      proposed
          .add(call('skill', '$label-skill', {'skill': personalTaskSkillId}));
      proposed.add(ModelTurnDecision(
        toolCalls: [
          for (var index = 0; index < toolCallIds.length; index++)
            ModelToolCall(
              toolName: personalTaskTool,
              providerCallId: toolCallIds[index],
              sequence: index,
              arguments: {
                'title': '$label 任务 ${index + 1}',
                'prompt': '  为 $label 整理第 ${index + 1} 项交接。\n保留原文。  ',
                'runAt': switch (index) {
                  0 when startFirstNow => 'now',
                  0 => '${date}T06:15:00+05:30',
                  _ => '${date}T21:50:00+05:30',
                },
              },
            ),
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false,
      ));
    }

    void checkTaskAccess(int firstRequest) {
      final discovery = model.requests[firstRequest];
      final activated = model.requests[firstRequest + 1];
      expect(discovery.tools, contains('skill'));
      expect(discovery.tools, isNot(contains(personalTaskTool)));
      expect(discovery.inputs, anyElement(contains('- $personalTaskSkillId:')));
      expect(activated.tools, contains(personalTaskTool));
    }

    final otherGroup = ChatGroup(title: '另一个会话');
    final otherGroupId = await database.insertGroup(otherGroup);
    await database
        .insertSessionRuntimeConfig(runtime.copyWith(groupId: otherGroupId));
    final aRequests = model.requests.length;
    final beforeImmediate = DateTime.now();
    prepareTaskBatch('甲组', startFirstNow: true);
    final firstSend = controller.sendMessage(
      '为甲组分别安排两项一次性后台任务。第一项现在开始，第二项在 $date 晚上 9:50（印度时间）开始。',
    );
    try {
      await firstSchedule.future.timeout(const Duration(seconds: 15));
      checkTaskAccess(aRequests);
      expect(container.read(activePendingToolConfirmationProvider), isNull);
      expect(scheduled, hasLength(1));
      final firstPlan = (await tasks.list()).single;
      expect(firstPlan.title, '甲组 任务 1');
      expect(
          firstPlan.runAt.millisecondsSinceEpoch,
          inInclusiveRange(beforeImmediate.millisecondsSinceEpoch,
              DateTime.now().millisecondsSinceEpoch));

      await controller.selectGroup(otherGroup.copyWith(id: otherGroupId));
      await tester.pumpAndSettle();
      final bRequests = model.requests.length;
      prepareTaskBatch('乙组');
      await controller.sendMessage(
        '在 $date 早上 6:15 和晚上 9:50（印度时间）分别安排一项一次性后台任务，整理乙组的两项交接。',
      );
      checkTaskAccess(bRequests);
      await tester.pumpAndSettle();
      expect(container.read(activePendingToolConfirmationProvider), isNull);
      expect(
          find.byKey(const ValueKey('pending-decision-button')), findsNothing);
      expect(scheduled, hasLength(3));
      expect((await turns.getTurnsByGroup(otherGroupId)).single.status,
          ChatTurnStatus.completed);
    } finally {
      releaseFirstSchedule.complete();
      await firstSend;
    }
    expect(scheduled, hasLength(4));
    final plans = await tasks.list();
    expect(plans.map((task) => task.title),
        unorderedEquals(['甲组 任务 1', '甲组 任务 2', '乙组 任务 1', '乙组 任务 2']));
    expect(plans.map((task) => task.id).toSet(), hasLength(4));
    for (final (label, ownerId) in [('甲组', groupId), ('乙组', otherGroupId)]) {
      final turn = (await turns.getTurnsByGroup(ownerId)).single;
      expect(turn.status, ChatTurnStatus.completed);
      final transcript = await events.listEventsByTurn(turn.id!);
      expect(transcript.map((event) => event.eventType),
          isNot(contains(ChatEventType.assistantToolConfirmation)));
      final taskResults = transcript
          .where((event) =>
              event.eventType == ChatEventType.toolResult &&
              event.payloadJson?['toolName'] == personalTaskTool)
          .toList();
      expect(taskResults, hasLength(2));
      for (var index = 0; index < toolCallIds.length; index++) {
        final entry = taskResults[index];
        final result = ToolResult.fromJson(entry.payloadJson!);
        final task =
            plans.singleWhere((task) => task.title == '$label 任务 ${index + 1}');
        expect(entry.groupId, ownerId);
        expect(entry.turnId, turn.id);
        expect(result.status, ToolExecutionStatus.success);
        expect(result.providerCallId, toolCallIds[index]);
        expect(result.data['taskId'], task.id);
        expect(result.data['scheduleStatus'], 'scheduled');
        expect(result.data.containsKey('modelLabel'), isFalse);
        expect(task.prompt, '  为 $label 整理第 ${index + 1} 项交接。\n保留原文。  ');
        expect(task.fromChat, isTrue);
        expect(task.originGroupId, ownerId);
        expect(task.model, isNull);
        expect(task.runAt.millisecondsSinceEpoch,
            scheduled.singleWhere((job) => job['id'] == task.id)['earliestMs']);
        if (label != '甲组' || index != 0) {
          expect(task.runAt.toUtc(), fixedTimes[index]);
        }
        final stepId = entry.payloadJson!['stepId'] as int;
        final row = (await connection.query('personal_tasks',
                columns: ['request_key'],
                where: 'id = ?',
                whereArgs: [task.id]))
            .single;
        expect(row['request_key'], '${turn.id}:$stepId');
      }
    }
    final originalPlan = plans.singleWhere((task) => task.title == '甲组 任务 2');
    final taskCard =
        find.byKey(ValueKey(('personal-task-card', originalPlan.id)));
    expect(taskCard, findsNothing);
    await controller.selectGroup(group.copyWith(id: groupId));
    await tester.pumpAndSettle();
    if (taskCard.evaluate().isEmpty) {
      await tester.scrollUntilVisible(taskCard, -180,
          scrollable: find
              .descendant(
                of: find.byType(ChatMessageList),
                matching: find.byType(Scrollable),
              )
              .first);
    }
    await tap(taskCard);
    const editedTitle = '交付条件与例外复核';
    const editedPrompt = '  逐条列出交接例外。\n\n保留原始空行。  ';
    final titleField = find.byKey(const ValueKey('personal-task-title'));
    final promptField = find.byKey(const ValueKey('personal-task-prompt'));
    expect(tester.widget<TextField>(promptField).controller!.text,
        originalPlan.prompt);
    await tester.ensureVisible(titleField);
    await tester.enterText(titleField, ' $editedTitle ');
    await tester.ensureVisible(promptField);
    await tester.enterText(promptField, editedPrompt);
    await tester.pumpAndSettle();
    await tap(find.byKey(const ValueKey('personal-task-time')));
    final timeFields = find.descendant(
      of: find.byType(TimePickerDialog),
      matching: find.byType(TextFormField),
    );
    expect(timeFields, findsNWidgets(2));
    await tester.enterText(timeFields.at(0), '14');
    await tester.enterText(timeFields.at(1), '37');
    await tap(find.text('确定时间'));
    expect(find.byKey(const ValueKey('personal-task-model')), findsNothing);
    expect((await tasks.get(originalPlan.id))?.title, originalPlan.title);
    expect(scheduled, hasLength(4));
    await tap(find.byKey(const ValueKey('personal-task-save')));

    final local = originalPlan.runAt.toLocal();
    final editedTime =
        DateTime(local.year, local.month, local.day, 14, 37).toUtc();
    final updatedPlan = (await tasks.get(originalPlan.id))!;
    expect(updatedPlan.id, originalPlan.id);
    expect(updatedPlan.revision, originalPlan.revision + 1);
    expect(updatedPlan.title, editedTitle);
    expect(updatedPlan.prompt, editedPrompt);
    expect(updatedPlan.runAt.toUtc(), editedTime);
    expect(updatedPlan.model, isNull);
    expect(container.read(currentSessionRuntimeConfigProvider)?.modelId,
        'fixture-planner');
    expect(await tasks.list(), hasLength(4));
    expect(scheduled, hasLength(5));
    expect(scheduled.last, {
      'id': updatedPlan.id,
      'revision': updatedPlan.revision,
      'earliestMs': editedTime.millisecondsSinceEpoch,
    });
    expect(cancelled, [
      {'id': originalPlan.id, 'revision': originalPlan.revision},
    ]);
    expect(
        await tasks.claim(originalPlan.id, originalPlan.revision, editedTime),
        isNull);
    expect(find.descendant(of: taskCard, matching: find.text(editedTitle)),
        findsOneWidget);

    final immediate = plans.singleWhere((task) => task.title == '甲组 任务 1');
    await container.read(sessionRuntimeConfigServiceProvider).updateRuntime(
          groupId: groupId,
          providerId: 'task-chat-runtime',
          modelId: 'fixture-current',
        );
    await controller.selectGroup(group.copyWith(id: groupId));
    await tester.pumpAndSettle();
    const scheduledAnswer = '甲组后台复核已完成。';
    final taskRequestStarted = Completer<void>();
    final releaseTaskRequest = Completer<void>();
    final taskModel = PersonalTaskFixtureModel(
      respond: () async {
        taskRequestStarted.complete();
        await releaseTaskRequest.future;
        return const ModelTurnDecision(
          assistantMessage: scheduledAnswer,
          toolCalls: [],
          providerState: {},
          isTerminal: true,
        );
      },
    );
    final worker = PersonalTaskWorker(
      repository: tasks,
      settings: settings,
      runs: container.read(agentRunManagerProvider),
      createModel: (config) {
        expect(config.model, 'fixture-current');
        return taskModel;
      },
    );
    final execution =
        worker.execute(immediate.id, immediate.revision, retried: false);
    const queuedFollowUp = '请继续在对话中整理我的补充。';
    final interactiveRequests = model.requests.length;
    try {
      await taskRequestStarted.future.timeout(const Duration(seconds: 15));
      await controller.sendMessage(queuedFollowUp);
      expect(model.requests, hasLength(interactiveRequests));
      await controller.selectGroup(otherGroup.copyWith(id: otherGroupId));
      await tester.pumpAndSettle();
    } finally {
      releaseTaskRequest.complete();
    }
    expect(await execution, 'success');
    expect(taskModel.requests.single.inputs, [immediate.prompt.trim()]);
    final finished = (await tasks.get(immediate.id))!;
    expect(finished.originGroupId, groupId);
    expect(finished.resultGroupId, isNull);
    final deliveredTurnId = finished.resultTurnId!;
    final receiptUpdates = <int?>[];
    final receiptListener = container.listen(
        personalTaskPublishedTurnProvider(immediate.id),
        (_, next) => receiptUpdates.add(next));
    addTearDown(receiptListener.close);
    await container
        .read(personalTaskChatDeliveryProvider)
        .publish(groupId: groupId, turnId: deliveredTurnId);
    expect(receiptUpdates, [deliveredTurnId]);
    final delivered = container.read(messagesForGroupProvider(groupId)).last;
    expect(delivered.text, scheduledAnswer);
    expect(delivered.payloadJson?['agentTurnId'], deliveredTurnId);
    final deliveredInput = container
        .read(messagesForGroupProvider(groupId))
        .singleWhere((row) =>
            row.isUser && row.payloadJson?['agentTurnId'] == deliveredTurnId);
    expect(deliveredInput.text, immediate.prompt);
    expect(container.read(unreadConversationResultIdProvider(groupId)),
        delivered.id);
    expect(container.read(currentGroupProvider)?.id, otherGroupId);
    expect(container.read(messagesProvider).map((row) => row.text),
        isNot(contains(scheduledAnswer)));
    expect(await database.getAllGroups(), hasLength(2));
    final deliveredTurn = await turns.getTurn(deliveredTurnId);
    expect(deliveredTurn?.groupId, groupId);
    expect(deliveredTurn?.modelName, 'fixture-current');
    final coordinator = container.read(chatSendCoordinatorProvider)
        as DefaultChatSendCoordinator;
    await coordinator.resumeQueuedAfterScheduledTask(groupId);
    expect(model.requests, hasLength(interactiveRequests + 1));
    expect(
        (await turns.getTurnsByGroup(groupId)).last.userInput, queuedFollowUp);
    expect(container.read(currentGroupProvider)?.id, otherGroupId);
    await controller.selectGroup(group.copyWith(id: groupId));
    await tester.pumpAndSettle();
    expect(container.read(messagesProvider).map((row) => row.id),
        contains(delivered.id));
    final completedCard =
        find.byKey(ValueKey(('personal-task-card', immediate.id)));
    if (completedCard.evaluate().isEmpty) {
      await tester.scrollUntilVisible(completedCard, -180,
          scrollable: find
              .descendant(
                of: find.byType(ChatMessageList),
                matching: find.byType(Scrollable),
              )
              .first);
    }
    await tester.ensureVisible(completedCard);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: completedCard, matching: find.textContaining('已完成')),
        findsOneWidget);

    const skillId = 'release-review';
    const instructions = '## 核对步骤\n先读交付记录，再提炼缺口和截止日期。';
    Future<int> proposeSkill(String identity, {bool slash = false}) => propose(
          '${slash ? '/skill-creator ' : ''}把交付记录核对流程创建为一个 Skill。',
          CreateSkillToolHandler.name,
          identity,
          const {
            'name': skillId,
            'description': '核对交付记录与截止日期',
            'instructions': instructions,
          },
          '确认创建',
          skillId: 'skill-creator',
          slash: slash,
        );
    Future<List<String>> authoredSkills() async =>
        (await skillRuntime.listInstalledSkills())
            .where((item) => !item.isPreinstalled)
            .map((item) => item.id)
            .toList();
    final declinedSkill = await proposeSkill('skill-declined');
    expect(await authoredSkills(), isEmpty);
    await tap(find.text('拒绝'));
    await waitForDecision(declinedSkill, ChatTurnStatus.cancelled);
    expect(await authoredSkills(), isEmpty);
    expect(installApprovals, isEmpty);

    final approvedSkill = await proposeSkill('skill-approved', slash: true);
    final stepId = container
        .read(activePendingToolConfirmationProvider)!
        .invocation
        .stepId;
    expect(stepId, isNotNull);
    expect(await authoredSkills(), isEmpty);
    await tap(find.text('查看完整指令'));
    expect(find.widgetWithText(SelectableText, instructions), findsOneWidget);
    expect(await authoredSkills(), isEmpty);
    await tap(find.byTooltip('关闭'));
    await tap(find.text('确认创建'));
    await waitForDecision(approvedSkill, ChatTurnStatus.completed);
    expect(await authoredSkills(), [skillId]);
    final result = await toolResult(approvedSkill);
    expect(result.status, ToolExecutionStatus.success);
    expect(result.providerCallId, 'skill-approved');
    expect(result.data['command'], '/$skillId');
    expect(installApprovals, {'$approvedSkill:$stepId'});
    final activation = await skillParser.parse('/$skillId 核对这份记录');
    expect(activation.cleanedUserText, '核对这份记录');
    expect(activation.invokedSkill?.instructionBody, '$instructions\n');
    expect(await tasks.list(), hasLength(4));

    await tester.pumpWidget(const SizedBox.shrink());
    (binding.reportData ??= {})['chatCreationApproval'] = {'status': 'passed'};
    debugPrint('CHAT_CREATION_APPROVAL_PASSED');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
