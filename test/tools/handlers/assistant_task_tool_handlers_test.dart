import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/handlers/assistant_task_tool_handlers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 30);
  const model = LLMConfig(
    apiKey: 'fixture',
    apiUrl: 'https://example.invalid',
    model: 'assistant-home-model',
  );
  const projector = ToolResultContextProjector();

  Future<AssistantTaskReceipt> unexpectedDelegation({
    required String requestId,
    required String prompt,
    required LLMConfig model,
    String? title,
    int? taskId,
    required bool Function() ownsExecution,
  }) async =>
      fail('Invalid calls must not reach the host');

  Future<ToolResult> execute(
    ToolHandler handler,
    Map<String, dynamic> arguments, {
    int groupId = 1,
    int turnId = 2,
    String? callId = '2:3',
    bool Function()? isCancellationRequested,
  }) async {
    final manager = AgentRunManager();
    late ToolResult result;
    final run = manager.start(
      groupId: 1,
      execute: (run) async {
        run.bindTurn(2);
        result = await handler.execute(ToolExecutionContext(
          groupId: groupId,
          toolName: handler.definition.name,
          arguments: arguments,
          history: const [],
          now: now,
          callId: callId,
          localAgentExecution: (
            run: run,
            turnId: turnId,
            model: model,
            locale: PromptLocale.english,
          ),
          isCancellationRequested: isCancellationRequested,
        ));
        return AgentRunOutcome.completed;
      },
    );
    await run!.done;
    return result;
  }

  test('delegates new work with the owning model and projects acceptance',
      () async {
    const prompt = 'Research public transit passes.\nCompare weekend prices.';
    final handler = DelegateAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: ({
        required requestId,
        required prompt,
        required model,
        title,
        taskId,
        required ownsExecution,
      }) async {
        expect(requestId, '2:3');
        expect(model.model, 'assistant-home-model');
        expect(
            prompt, 'Research public transit passes.\nCompare weekend prices.');
        expect(title, 'Transit passes');
        expect(taskId, isNull);
        expect(ownsExecution(), isTrue);
        return const AssistantTaskReceipt(
          taskId: 7,
          title: 'Transit passes',
          queued: false,
        );
      },
    );
    final prepared = await handler.normalizeArguments(
      rawArguments: {
        'title': ' Transit passes ',
        'prompt': prompt,
      },
      userMessage: prompt,
      history: const [],
      now: now,
    );
    expect(prepared.normalizedArguments, {
      'title': 'Transit passes',
      'prompt': prompt,
    });
    final result = await execute(handler, prepared.normalizedArguments);

    expect(result.status, ToolExecutionStatus.success);
    expect(
        result.data, {'taskId': 7, 'title': 'Transit passes', 'queued': false});
    expect(
        projector.projectToContextText(result),
        allOf(contains('taskId: 7'),
            contains('Execution status is not confirmed')));
  });

  test('continues by exact task ID and forwards cancellation to the host',
      () async {
    var cancel = false;
    var stillOwnsExecution = true;
    ({int? taskId, String? title})? destination;
    final handler = ContinueAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: ({
        required requestId,
        required prompt,
        required model,
        title,
        taskId,
        required ownsExecution,
      }) async {
        destination = (taskId: taskId, title: title);
        cancel = true;
        stillOwnsExecution = ownsExecution();
        throw StateError('mutation was cancelled');
      },
    );
    const arguments = {'taskId': 7, 'prompt': 'Include family fares.'};
    final result = await execute(handler, arguments,
        isCancellationRequested: () => cancel);

    expect(destination, (taskId: 7, title: null));
    expect(stillOwnsExecution, isFalse);
    expect(result.status, ToolExecutionStatus.failure);
    expect(result.data, {'outcome': 'unconfirmed'});
    expect(projector.projectToContextText(result),
        contains('outcome: unconfirmed'));
  });

  test('uses separate closed schemas for creating and continuing tasks', () {
    final delegate = DelegateAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: unexpectedDelegation,
    );
    final followUp = ContinueAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: unexpectedDelegation,
    );
    for (final (handler, targetArgument, targetType) in [
      (delegate, 'title', 'string'),
      (followUp, 'taskId', 'integer'),
    ]) {
      final schema = handler.definition.toPlannerJsonSchema();
      final properties = schema['properties'] as Map;
      expect(properties.keys, [targetArgument, 'prompt']);
      expect(properties[targetArgument]['type'], targetType);
      expect(properties['prompt']['type'], 'string');
      expect(schema['required'], [targetArgument, 'prompt']);
      expect(schema['additionalProperties'], isFalse);
    }
  });

  test('rejects unexpected arguments and detached or stale call identities',
      () async {
    final handler = DelegateAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: unexpectedDelegation,
    );
    const valid = {'title': 'Transit passes', 'prompt': 'Compare prices'};
    for (final arguments in [
      {...valid, 'taskId': 7},
      {...valid, 'taskId': null},
      {'prompt': valid['prompt']},
      {...valid, 'model': 'not-authorized'},
      {...valid, 'title': 'a' * 121},
      {...valid, 'prompt': 'a' * 8001},
    ]) {
      final prepared = await handler.normalizeArguments(
        rawArguments: arguments,
        userMessage: 'Delegate work',
        history: const [],
        now: now,
      );
      expect(prepared.isValid, isFalse);
    }
    for (final result in [
      await execute(handler, valid, callId: null),
      await execute(handler, valid, groupId: 9),
      await execute(handler, valid, turnId: 9),
    ]) {
      expect(result.errorMessage, 'assistant_task_owner_unavailable');
    }
  });

  test('validates and projects a continuation receipt for the exact task',
      () async {
    final handler = ContinueAssistantTaskToolHandler(
      ownsExecution: () => true,
      delegate: ({
        required requestId,
        required prompt,
        required model,
        title,
        taskId,
        required ownsExecution,
      }) async {
        expect(taskId, 7);
        expect(title, isNull);
        return const AssistantTaskReceipt(
          taskId: 7,
          title: 'Transit passes',
          queued: true,
        );
      },
    );
    const valid = {'taskId': 7, 'prompt': 'Include family fares.'};
    for (final invalid in [
      {...valid, 'title': null},
      {...valid, 'title': 'Other task'},
      {...valid, 'taskId': 7.0},
      {...valid, 'taskId': -1},
    ]) {
      final prepared = await handler.normalizeArguments(
        rawArguments: invalid,
        userMessage: 'Continue work',
        history: const [],
        now: now,
      );
      expect(prepared.isValid, isFalse);
    }
    final prepared = await handler.normalizeArguments(
      rawArguments: valid,
      userMessage: 'Continue work',
      history: const [],
      now: now,
    );
    final result = await execute(handler, prepared.normalizedArguments);

    expect(result.toolName, 'continue_assistant_task');
    expect(result.status, ToolExecutionStatus.success);
    expect(
        result.data, {'taskId': 7, 'title': 'Transit passes', 'queued': true});
    expect(projector.projectToContextText(result),
        allOf(contains('taskId: 7'), contains('accepted into the task queue')));
  });

  test('catalog exposes bounded title and status receipts to the planner',
      () async {
    final handler = ListAssistantTasksToolHandler(
      ownsExecution: () => true,
      list: ({required limit}) async {
        expect(limit, ListAssistantTasksToolHandler.limit);
        return [
          for (var id = 1; id <= limit + 1; id++)
            AssistantTaskSummary(
              taskId: id,
              title: 'Travel task $id',
              status: 'awaiting_user',
            ),
        ];
      },
    );
    final result = await execute(handler, {});

    expect(
        result.data['tasks'], hasLength(ListAssistantTasksToolHandler.limit));
    expect((result.data['tasks'] as List).first, {
      'taskId': 1,
      'title': 'Travel task 1',
      'status': 'awaiting_user',
    });
    expect(projector.projectToContextText(result),
        contains('taskId: 1, title: "Travel task 1", status: "awaiting_user"'));
  });

  test('a task catalog read can be cancelled before its results are returned',
      () async {
    var active = true;
    final handler = ListAssistantTasksToolHandler(
      ownsExecution: () => active,
      list: ({required limit}) async {
        active = false;
        return const [
          AssistantTaskSummary(
              taskId: 1, title: 'Private work', status: 'queued'),
        ];
      },
    );

    final result = await execute(handler, {});

    expect(result.errorMessage, 'assistant_task_owner_unavailable');
    expect(result.data, isEmpty);
  });
}
