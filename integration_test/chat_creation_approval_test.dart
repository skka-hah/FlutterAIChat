import 'dart:io';

import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/personal_task_service.dart';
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
      'chat proposals create one task and one Skill only after approval',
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
    final preferences = await SharedPreferences.getInstance();
    final policy = ToolPolicyService(repository: settings);
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);
    await policy.trustTool(CreatePersonalTaskToolHandler.name);
    await policy.trustTool(CreateSkillToolHandler.name);

    // Only the native enqueue acknowledgement is simulated. The persisted
    // record, model binding and all conversation writes use production code.
    const scheduler = MethodChannel('chat_creation_approval/scheduler');
    final scheduled = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(scheduler,
        (call) async {
      expect(call.method, 'schedule');
      scheduled.add(Map<Object?, Object?>.from(call.arguments as Map));
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(scheduler, null));
    final tasks = PersonalTaskRepository(database);
    final taskService = PersonalTaskService(
        repository: tasks, settings: settings, channel: scheduler);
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
                modelChoice: taskService.modelChoice,
                ownsExecution: ownsExecution,
                schedule: ({
                  required title,
                  required prompt,
                  required runAt,
                  required model,
                  required requestId,
                }) =>
                    taskService.schedule(
                        title: title,
                        prompt: prompt,
                        runAt: runAt,
                        model: model,
                        requestId: requestId,
                        canCreate: ownsExecution),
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

    Future<void> waitForDecision(int turnId, ChatTurnStatus status) async {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(deadline)) {
        final turn = await turns.getTurn(turnId);
        if (turn?.status == status &&
            container.read(agentRunManagerProvider).mainTurnForGroup(groupId) ==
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

    final nextDay = DateTime.now().toUtc().add(const Duration(days: 1));
    final date = nextDay.toIso8601String().split('T').first;
    final expected =
        DateTime.utc(nextDay.year, nextDay.month, nextDay.day, 0, 45);
    const taskPrompt = '核对交付条件。\n只使用这段原始文字。';
    final taskArgs = {
      'title': '交付条件复核',
      'prompt': taskPrompt,
      'runAt': '${date}T06:15:00+05:30',
    };
    Future<int> proposeTask(String identity) => propose(
        '到 $date 早上 6:15（印度时间），请在后台核对这些交付条件。$taskPrompt',
        CreatePersonalTaskToolHandler.name,
        identity,
        taskArgs,
        '确认安排',
        skillId: 'create-personal-task');

    final declinedTask = await proposeTask('task-declined');
    expect(await tasks.list(), isEmpty);
    expect(scheduled, isEmpty);
    await tap(find.text('拒绝'));
    await waitForDecision(declinedTask, ChatTurnStatus.cancelled);
    expect(await tasks.list(), isEmpty);
    expect(scheduled, isEmpty);

    final approvedTask = await proposeTask('task-approved');
    expect(await tasks.list(), isEmpty);
    expect(scheduled, isEmpty);
    expect(find.textContaining('本机时间'), findsOneWidget);
    expect(find.textContaining('Personal Task Fixture'), findsOneWidget);
    await tap(find.text('查看完整任务'));
    expect(find.widgetWithText(SelectableText, taskPrompt), findsOneWidget);
    expect(await tasks.list(), isEmpty);
    await tap(find.byTooltip('关闭'));
    await tap(find.text('确认安排'));
    await waitForDecision(approvedTask, ChatTurnStatus.completed);
    final task = (await tasks.list()).single;
    expect(task.prompt, taskPrompt);
    expect(task.runAt.toUtc(), expected);
    expect(task.model.modelId, 'fixture-planner');
    expect(scheduled.single['earliestMs'], expected.millisecondsSinceEpoch);
    final taskResult = await toolResult(approvedTask);
    expect(taskResult.status, ToolExecutionStatus.success);
    expect(taskResult.providerCallId, 'task-approved');
    expect(taskResult.data['taskId'], task.id);
    expect(taskResult.data['runAt'], expected.toIso8601String());
    expect(taskResult.data['scheduleStatus'], 'scheduled');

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
    expect(await tasks.list(), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    (binding.reportData ??= {})['chatCreationApproval'] = {'status': 'passed'};
    debugPrint('CHAT_CREATION_APPROVAL_PASSED');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
