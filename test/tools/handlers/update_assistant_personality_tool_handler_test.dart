import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const name = UpdateAssistantPersonalityToolHandler.name;
  const text = '  # 工作偏好\n先给结论，引用原始资料。  ';
  late AssistantProfileStore store;
  late ToolPolicyService policy;
  late ToolOrchestratorService orchestrator;
  var hasOwner = true;

  setUp(() async {
    final directory =
        await Directory.systemTemp.createTemp('assistant_profile');
    addTearDown(() => directory.delete(recursive: true));
    hasOwner = true;
    store = AssistantProfileStore(rootDirectoryProvider: () async => directory);
    SharedPreferences.setMockInitialValues({});
    policy = ToolPolicyService(
      repository: AppSettingsRepository(await SharedPreferences.getInstance()),
    );
    orchestrator = ToolOrchestratorService(
      runtimeRegistry: ToolRuntimeRegistry(handlers: [
        UpdateAssistantPersonalityToolHandler(
          store: store,
          ownsExecution: () => hasOwner,
        ),
      ]),
      toolPolicyService: policy,
    );
  });

  Future<T> withOwner<T>(Future<T> Function(AgentRun run) operation) async {
    final manager = AgentRunManager();
    late T result;
    final run = manager.start(
      groupId: 1,
      execute: (owner) async {
        owner.bindTurn(2);
        result = await operation(owner);
        return AgentRunOutcome.completed;
      },
    );
    await run!.done;
    return result;
  }

  Future<ToolInvocation> propose(
    AgentRun run, {
    Map<String, dynamic> arguments = const {'text': text},
  }) async {
    final pending = await orchestrator.executeToolInvocation(
      groupId: 1,
      localAgentExecution: _execution(run),
      trustTool: true,
      invocation: ToolInvocation(
        toolName: name,
        arguments: arguments,
        stepId: 3,
        status: ToolInvocationStatus.proposed,
        summary: '更新助手人格',
        requiresConfirmation: false,
      ),
    );
    expect(pending.toolResult, isNull);
    return pending.toolInvocation!;
  }

  test('every execution mode requires per-call approval before saving',
      () async {
    final previous = await store.read();
    await policy.trustTool(name);
    for (final mode in ToolExecutionMode.values) {
      await policy.saveExecutionMode(mode);
      final invocation = await withOwner(propose);
      expect(invocation.status, ToolInvocationStatus.awaitingConfirmation);
      expect(invocation.arguments, {
        'text': text,
        'expectedRevision': previous.revision,
      });
      expect((await store.read()).text, previous.text);
    }
  });

  test('approval writes the exact reviewed Markdown and a bounded receipt',
      () async {
    final invocation = await withOwner(propose);
    final persisted = ToolInvocation.fromJson(
        jsonDecode(jsonEncode(invocation.toJson())) as Map<String, dynamic>);
    final result = await withOwner((run) => orchestrator.executeToolInvocation(
          groupId: 1,
          localAgentExecution: _execution(run),
          invocation: persisted,
          explicitlyConfirmed: true,
        ));

    expect((await store.read()).text, text);
    expect(result.toolResult?.status, ToolExecutionStatus.success);
    expect(result.toolResult?.data, {'profileUpdated': true});
    expect(
        const ToolResultContextProjector()
            .projectToContextText(result.toolResult!),
        'The assistant personality profile was saved.');
  });

  test('an approved older proposal preserves a newer manual save', () async {
    final invocation = await withOwner(propose);
    final previous = await store.read();
    await store.save('人工编辑', expectedRevision: previous.revision);

    final result = await withOwner((run) => orchestrator.executeToolInvocation(
          groupId: 1,
          localAgentExecution: _execution(run),
          invocation: invocation,
          explicitlyConfirmed: true,
        ));

    expect(result.toolResult?.errorMessage, 'assistant_personality_conflict');
    expect((await store.read()).text, '人工编辑');
  });

  test('approval from a former owner cannot save a profile', () async {
    final previous = await store.read();
    final invocation = await withOwner(propose);
    hasOwner = false;

    final result = await withOwner((run) => orchestrator.executeToolInvocation(
          groupId: 1,
          localAgentExecution: _execution(run),
          invocation: invocation,
          explicitlyConfirmed: true,
        ));

    expect(result.toolResult?.errorMessage,
        'assistant_personality_confirmation_required');
    expect((await store.read()).revision, previous.revision);
  });
}

({
  AgentRun run,
  int turnId,
  LLMConfig model,
  PromptLocale locale,
}) _execution(AgentRun run) => (
      run: run,
      turnId: 2,
      model: const LLMConfig(
        apiKey: 'fixture',
        apiUrl: 'https://example.invalid',
        model: 'fixture',
      ),
      locale: PromptLocale.english,
    );
