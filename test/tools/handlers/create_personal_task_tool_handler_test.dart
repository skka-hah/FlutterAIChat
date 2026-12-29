import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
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
  const approvedModel = TurnModelBinding(
    providerId: 'approved-provider',
    modelId: 'approved-model',
    style: ApiStyle.chatCompletions,
    endpoint: 'endpoint-fingerprint',
  );

  var acknowledged = true;
  var ownsExecution = true;
  var modelResolutions = 0;
  final requests = <({
    String title,
    String prompt,
    DateTime runAt,
    TurnModelBinding model,
    String id,
  })>[];
  late CreatePersonalTaskToolHandler handler;

  setUp(() {
    acknowledged = true;
    ownsExecution = true;
    modelResolutions = 0;
    requests.clear();
    handler = CreatePersonalTaskToolHandler(
      modelChoice: () async {
        modelResolutions++;
        return (
          label: 'Approved provider · Approved model',
          binding: approvedModel
        );
      },
      ownsExecution: () => ownsExecution,
      schedule: (
          {required title,
          required prompt,
          required runAt,
          required model,
          required requestId}) async {
        requests.add((
          title: title,
          prompt: prompt,
          runAt: runAt,
          model: model,
          id: requestId
        ));
        return PersonalTask(
          id: 42,
          revision: 1,
          title: title,
          prompt: prompt,
          model: model,
          runAt: runAt,
          expiresAt: runAt.add(const Duration(minutes: 30)),
          status: PersonalTaskStatus.planned,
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

  ToolExecutionContext context(
    Map<String, dynamic> arguments, {
    bool approved = true,
    String? callId = 'turn:2:step:19',
    DateTime? time,
  }) =>
      ToolExecutionContext(
        groupId: 1,
        toolName: CreatePersonalTaskToolHandler.name,
        arguments: arguments,
        history: const [],
        now: time ?? now,
        explicitlyConfirmed: approved,
        callId: callId,
      );

  test('advertises only required planner inputs and requires explicit approval',
      () {
    final definition = handler.definition;
    expect(definition.name, 'create_personal_task');
    expect(definition.requiresExplicitApproval, isTrue);
    expect(definition.argumentSchema!.properties.keys,
        ['title', 'prompt', 'runAt']);
    expect(definition.argumentSchema!.required, ['title', 'prompt', 'runAt']);
  });

  test('normalizes the exact instant and replaces planner binding metadata',
      () async {
    final result = await prepare({
      ...input,
      'modelLabel': 'Planner-selected model',
      'modelBinding': {'modelId': 'unapproved'},
    });

    expect(result, {
      'title': 'Write a summary',
      'prompt': prompt,
      'runAt': '2026-07-02T05:10:30.000Z',
      'modelLabel': 'Approved provider · Approved model',
      'modelBinding': approvedModel.toJson(),
    });
    expect(requests, isEmpty);
  });

  test(
      'rejects missing, ambiguous, past and overflowing times before model resolution',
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
    expect(modelResolutions, 0);
    expect(requests, isEmpty);
  });

  test(
      'uses the prepared instant for immediate execution and returns scheduler acknowledgement',
      () async {
    final arguments = await prepare({...input, 'runAt': 'now'});
    final result = await handler.execute(context(
      arguments,
      time: now.add(const Duration(minutes: 1)),
    ));

    expect(arguments['runAt'], '2026-07-01T13:00:00.000Z');
    expect(requests.single.runAt, now);
    expect(requests.single.prompt, prompt);
    expect(requests.single.model.toJson(), approvedModel.toJson());
    expect(requests.single.id, 'turn:2:step:19');
    expect(modelResolutions, 1);
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data, {
      'taskId': 42,
      'title': 'Write a summary',
      'runAt': '2026-07-01T13:00:00.000Z',
      'expiresAt': '2026-07-01T13:30:00.000Z',
      'scheduleStatus': 'scheduled',
    });
  });

  test('reports a saved plan that still awaits the scheduler', () async {
    acknowledged = false;
    final result = await handler.execute(context(await prepare()));

    expect(requests, hasLength(1));
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['taskId'], 42);
    expect(result.data['scheduleStatus'], 'awaiting_scheduler');
  });

  test(
      'requires approved current ownership and an unexpired plan before saving',
      () async {
    final arguments = await prepare({...input, 'runAt': 'now'});
    final unconfirmed =
        await handler.execute(context(arguments, approved: false));
    final unidentified =
        await handler.execute(context(arguments, callId: null));
    final expired = await handler.execute(context(
      arguments,
      time: now.add(const Duration(minutes: 30)),
    ));
    ownsExecution = false;
    final orphaned = await handler.execute(context(arguments));

    expect(unconfirmed.errorMessage, 'personal_task_confirmation_required');
    expect(unidentified.errorMessage, 'personal_task_confirmation_required');
    expect(expired.errorMessage, 'personal_task_window_expired');
    expect(orphaned.errorMessage, 'personal_task_owner_unavailable');
    expect(requests, isEmpty);
  });
}
