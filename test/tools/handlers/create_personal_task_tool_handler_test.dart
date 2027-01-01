import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 7, 1, 13);
  const prompt =
      '  Write a text summary about yesterday.\nEnd with next steps.  ';
  const input = {
    'title': '  Write a summary  ',
    'prompt': prompt,
    'runAt': '2026-07-02T13:10:30+08:00',
  };
  var acknowledged = true;
  var ownsExecution = true;
  final requests = <({
    String title,
    String prompt,
    DateTime runAt,
    PersonalTaskRecurrence recurrence,
    String id,
  })>[];
  late CreatePersonalTaskToolHandler handler;

  setUp(() {
    acknowledged = true;
    ownsExecution = true;
    requests.clear();
    handler = CreatePersonalTaskToolHandler(
      ownsExecution: () => ownsExecution,
      schedule: (
          {required title,
          required prompt,
          required runAt,
          required recurrence,
          required requestId}) async {
        requests.add((
          title: title,
          prompt: prompt,
          runAt: runAt,
          recurrence: recurrence,
          id: requestId,
        ));
        return PersonalTask(
          id: 42,
          revision: 1,
          title: title,
          prompt: prompt,
          runAt: runAt,
          expiresAt: runAt.add(const Duration(minutes: 30)),
          status: PersonalTaskStatus.planned,
          recurrence: recurrence,
          enqueuedAt: acknowledged ? now : null,
        );
      },
    );
  });

  Future<Map<String, dynamic>> prepare(
      [Map<String, dynamic> raw = input]) async {
    final result = await handler.normalizeArguments(
      rawArguments: raw,
      userMessage: '今天写一份明天会议的议程供我周五阅读。',
      history: const [],
      now: now,
    );
    expect(result.isValid, isTrue);
    return result.normalizedArguments;
  }

  Future<ToolResult> execute(
    Map<String, dynamic> arguments, {
    bool bindExecution = true,
    int groupId = 1,
    String? callId = '2:19',
    DateTime? time,
  }) async {
    final manager = AgentRunManager();
    late ToolResult result;
    final run = manager.start(
      groupId: 1,
      execute: (run) async {
        run.bindTurn(2);
        result = await handler.execute(ToolExecutionContext(
          groupId: groupId,
          toolName: CreatePersonalTaskToolHandler.name,
          arguments: arguments,
          history: const [],
          now: time ?? now,
          callId: callId,
          localAgentExecution: bindExecution
              ? (
                  run: run,
                  turnId: 2,
                  model: const LLMConfig(
                    apiKey: 'fixture',
                    apiUrl: 'https://example.invalid',
                    model: 'chat-model',
                  ),
                  locale: PromptLocale.english,
                )
              : null,
        ));
        return AgentRunOutcome.completed;
      },
    );
    await run!.done;
    return result;
  }

  test('advertises immediate scheduling scoped to the protected Skill', () {
    final definition = handler.definition;
    expect(definition.name, 'create_personal_task');
    expect(definition.resolvedRuntimeKind, ToolRuntimeKind.immediate);
    expect(definition.requiredPreinstalledSkillId, personalTaskSkillId);
    expect(definition.argumentSchema!.properties.keys,
        ['title', 'prompt', 'runAt', 'recurrence']);
    expect(definition.argumentSchema!.required, ['title', 'prompt', 'runAt']);
    expect(
      definition.argumentSchema!.properties['recurrence']!.enumValues,
      ['once', 'daily', 'weekdays', 'weekly'],
    );
  });

  test('normalizes the exact instant, default recurrence, and discards model metadata',
      () async {
    final result = await prepare({
      ...input,
      'modelLabel': 'Planner-selected model',
      'modelBinding': {'modelId': 'planner-selected'},
    });

    expect(result, {
      'title': 'Write a summary',
      'prompt': prompt,
      'runAt': '2026-07-02T05:10:30.000Z',
      'recurrence': 'once',
    });
    expect(requests, isEmpty);
  });

  test('accepts valid recurrence values and rejects unsupported ones',
      () async {
    for (final cadence in ['once', 'daily', 'weekdays', 'weekly']) {
      final normalized = await prepare({...input, 'recurrence': cadence});
      expect(normalized['recurrence'], cadence);
    }
    for (final invalid in ['monthly', 'every_day', 123, '']) {
      final result = await handler.normalizeArguments(
        rawArguments: {...input, 'recurrence': invalid},
        userMessage: 'Schedule my recurring task.',
        history: const [],
        now: now,
      );
      expect(result.errorCode, 'invalid_task_recurrence', reason: '$invalid');
    }
    expect(requests, isEmpty);
  });

  test(
      'rejects missing, ambiguous, past and overflowing times before scheduling',
      () async {
    for (final invalid in [
      null,
      '2026-07-02',
      '2026-07-02T13:10:30',
      '2026-02-29T13:10:30Z',
      '2026-11-31T13:10:30Z',
      '2026-07-02T24:10:30Z',
      '2026-07-02T13:10:30+08:79',
      '2026-07-01T12:59:59Z',
    ]) {
      final result = await handler.normalizeArguments(
        rawArguments: {...input, 'runAt': invalid},
        userMessage: 'Schedule my task.',
        history: const [],
        now: now,
      );
      expect(result.errorCode, 'invalid_task_run_at', reason: '$invalid');
    }
    expect(requests, isEmpty);
  });

  test(
      'uses the prepared instant for immediate execution and returns scheduler acknowledgement',
      () async {
    final arguments = await prepare({...input, 'runAt': 'now'});
    final result = await execute(
      arguments,
      time: now.add(const Duration(minutes: 1)),
    );

    expect(arguments['runAt'], '2026-07-01T13:00:00.000Z');
    expect(requests.single.runAt, now);
    expect(requests.single.prompt, prompt);
    expect(requests.single.recurrence, PersonalTaskRecurrence.once);
    expect(requests.single.id, '2:19');
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data, {
      'taskId': 42,
      'title': 'Write a summary',
      'runAt': '2026-07-01T13:00:00.000Z',
      'expiresAt': '2026-07-01T13:30:00.000Z',
      'recurrence': 'once',
      'scheduleStatus': 'scheduled',
    });
  });

  test('forwards explicit recurrence to scheduler and receipt payload',
      () async {
    final arguments = await prepare({...input, 'recurrence': 'weekdays'});
    final result = await execute(arguments);

    expect(requests.single.recurrence, PersonalTaskRecurrence.weekdays);
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['recurrence'], 'weekdays');
  });

  test('reports a saved plan that still awaits the scheduler', () async {
    acknowledged = false;
    final result = await execute(await prepare());

    expect(requests, hasLength(1));
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['taskId'], 42);
    expect(result.data['scheduleStatus'], 'awaiting_scheduler');
  });

  test('requires current local ownership, step identity and an unexpired plan',
      () async {
    final arguments = await prepare({...input, 'runAt': 'now'});
    final detached = await execute(arguments, bindExecution: false);
    final wrongGroup = await execute(arguments, groupId: 2);
    final unidentified = await execute(arguments, callId: null);
    final expired = await execute(
      arguments,
      time: now.add(const Duration(minutes: 30)),
    );
    ownsExecution = false;
    final orphaned = await execute(arguments);

    for (final result in [detached, wrongGroup, unidentified, orphaned]) {
      expect(result.errorMessage, 'personal_task_owner_unavailable');
    }
    expect(expired.errorMessage, 'personal_task_window_expired');
    expect(requests, isEmpty);
  });
}
