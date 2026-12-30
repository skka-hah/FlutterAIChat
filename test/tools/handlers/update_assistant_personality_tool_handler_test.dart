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
import 'package:ai_chat/services/tool_call_service.dart';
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
  const nextText = '# 工作偏好\n用简短的小标题。';
  late AppSettingsRepository settings;
  late AssistantProfileStore store;
  late ToolPolicyService policy;
  late ToolOrchestratorService orchestrator;
  AgentRun? executionOwner;
  var hasOwner = true;

  setUp(() async {
    final directory =
        await Directory.systemTemp.createTemp('assistant_profile');
    addTearDown(() => directory.delete(recursive: true));
    executionOwner = null;
    hasOwner = true;
    store = AssistantProfileStore(rootDirectoryProvider: () async => directory);
    SharedPreferences.setMockInitialValues({});
    settings = AppSettingsRepository(await SharedPreferences.getInstance());
    policy = ToolPolicyService(repository: settings);
    orchestrator = ToolOrchestratorService(
      runtimeRegistry: ToolRuntimeRegistry(handlers: [
        UpdateAssistantPersonalityToolHandler(
          store: store,
          executionOwner: () => executionOwner,
          ownsExecution: () => hasOwner,
        ),
      ]),
      toolPolicyService: policy,
    );
  });

  Future<T> withOwner<T>(
    Future<T> Function(AgentRun run) operation, {
    bool readProfile = true,
  }) async {
    final manager = AgentRunManager();
    late T result;
    final run = manager.start(
      groupId: 1,
      execute: (owner) async {
        owner.bindTurn(2);
        executionOwner = owner;
        try {
          if (readProfile) await store.readForPlanning(owner);
          result = await operation(owner);
          return AgentRunOutcome.completed;
        } finally {
          executionOwner = null;
        }
      },
    );
    await run!.done;
    return result;
  }

  Future<ToolPreparationResult> edit(
    AgentRun run, {
    ToolInvocation? invocation,
    String replacement = text,
    int stepId = 3,
    bool trustTool = false,
    bool explicitlyConfirmed = false,
  }) =>
      orchestrator.executeToolInvocation(
        groupId: 1,
        localAgentExecution: _execution(run),
        trustTool: trustTool,
        explicitlyConfirmed: explicitlyConfirmed,
        invocation: invocation ??
            ToolInvocation(
              toolName: name,
              arguments: {'text': replacement},
              stepId: stepId,
              status: ToolInvocationStatus.proposed,
              summary: '更新助手人格',
              requiresConfirmation: false,
            ),
      );

  Future<ToolInvocation> propose(AgentRun run) async {
    final pending = await edit(run);
    expect(pending.toolResult, isNull);
    expect(pending.toolInvocation?.status,
        ToolInvocationStatus.awaitingConfirmation);
    return pending.toolInvocation!;
  }

  test('conservative and balanced modes ask before saving an untrusted edit',
      () async {
    final previous = await store.read();
    for (final mode in [
      ToolExecutionMode.conservative,
      ToolExecutionMode.balanced,
    ]) {
      await policy.saveExecutionMode(mode);
      final pending = await withOwner((run) => edit(run, trustTool: true));
      expect(pending.toolResult, isNull, reason: mode.name);
      expect(
        pending.toolInvocation?.status,
        ToolInvocationStatus.awaitingConfirmation,
        reason: mode.name,
      );
      expect(pending.toolInvocation?.arguments, {
        'text': text,
        'expectedRevision': previous.revision,
      });
      expect((await store.read()).revision, previous.revision);
      expect(await settings.getTrustedToolNames(), isNot(contains(name)));
    }
  });

  test('aggressive mode saves directly without storing a per-tool grant',
      () async {
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);

    final result = await withOwner(edit);

    expect(result.toolResult?.status, ToolExecutionStatus.success);
    expect(result.toolInvocation?.requiresConfirmation, isFalse);
    expect((await store.read()).text, text);
    expect(await settings.getTrustedToolNames(), isNot(contains(name)));
  });

  test('pending permission cannot grant itself or write without approval',
      () async {
    final previous = await store.read();
    final invocation = await withOwner(propose);
    final result = await withOwner(
        (run) => edit(run, invocation: invocation, trustTool: true));

    expect(result.toolInvocation?.status,
        ToolInvocationStatus.awaitingConfirmation);
    expect(result.toolResult, isNull);
    expect((await store.read()).revision, previous.revision);
    expect(await settings.getTrustedToolNames(), isNot(contains(name)));

    await policy.trustTool(name);
    final stillPending =
        await withOwner((run) => edit(run, invocation: invocation));
    expect(stillPending.toolInvocation?.status,
        ToolInvocationStatus.awaitingConfirmation);
    expect(stillPending.toolResult, isNull);
    expect((await store.read()).revision, previous.revision);
  });

  test('allow once writes the exact reviewed Markdown with a bounded receipt',
      () async {
    final invocation = await withOwner(propose);
    final persisted = ToolInvocation.fromJson(
        jsonDecode(jsonEncode(invocation.toJson())) as Map<String, dynamic>);
    final result = await withOwner(
        (run) => edit(run, invocation: persisted, explicitlyConfirmed: true));

    expect((await store.read()).text, text);
    expect(result.toolResult?.status, ToolExecutionStatus.success);
    expect(result.toolResult?.data, {'profileUpdated': true});
    expect(
        const ToolResultContextProjector()
            .projectToContextText(result.toolResult!),
        'The assistant personality profile was saved.');
    expect(await settings.getTrustedToolNames(), isNot(contains(name)));
    final next =
        await withOwner((run) => edit(run, stepId: 4, replacement: nextText));
    expect(
        next.toolInvocation?.status, ToolInvocationStatus.awaitingConfirmation);
    expect((await store.read()).text, text);
  });

  test('trusted edits run directly and revocation restores prompts in balanced',
      () async {
    final invocation = await withOwner(propose);
    final granted = await withOwner((run) => edit(
          run,
          invocation: invocation,
          explicitlyConfirmed: true,
          trustTool: true,
        ));

    expect(granted.toolResult?.status, ToolExecutionStatus.success);
    expect(await settings.getTrustedToolNames(), contains(name));
    expect((await store.read()).text, text);

    for (final mode in ToolExecutionMode.values) {
      await policy.saveExecutionMode(mode);
      final replacement = '$nextText\n${mode.name}';
      final result = await withOwner(
          (run) => edit(run, replacement: replacement, stepId: 4 + mode.index));
      expect(result.toolResult?.status, ToolExecutionStatus.success,
          reason: mode.name);
      expect(result.toolInvocation?.requiresConfirmation, isFalse);
      expect((await store.read()).text, replacement);
    }

    await policy.untrustTool(name);
    await policy.saveExecutionMode(ToolExecutionMode.balanced);
    final previous = await store.read();
    final pending = await withOwner((run) => edit(run, stepId: 7));
    expect(pending.toolInvocation?.status,
        ToolInvocationStatus.awaitingConfirmation);
    expect(pending.toolResult, isNull);
    expect((await store.read()).revision, previous.revision);
  });

  test('blocking the tool prevents writes even with an existing grant',
      () async {
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);
    await policy.trustTool(name);
    await policy.blockTool(name);
    final previous = await store.read();

    final result = await withOwner(edit);

    expect(result.toolResult?.errorMessage, 'tool_blocked');
    expect((await store.read()).revision, previous.revision);
  });

  test('an approved older proposal preserves a newer manual save', () async {
    final invocation = await withOwner(propose);
    final previous = await store.read();
    await store.save('人工编辑', expectedRevision: previous.revision);

    final result = await withOwner(
        (run) => edit(run, invocation: invocation, explicitlyConfirmed: true));

    expect(result.toolResult?.errorMessage, 'assistant_personality_conflict');
    expect((await store.read()).text, '人工编辑');
  });

  test('a direct edit cannot overwrite a manual save made after planning read',
      () async {
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);
    final result = await withOwner((run) async {
      final shown = await store.readForPlanning(run);
      await store.save('人工编辑', expectedRevision: shown.revision);
      return edit(run);
    }, readProfile: false);

    expect(result.toolResult?.errorMessage, 'assistant_personality_conflict');
    expect((await store.read()).text, '人工编辑');
  });

  test('an attempt without a planning read cannot reuse an earlier snapshot',
      () async {
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);
    final previous = await store.read();
    await withOwner((_) async {});

    final result = await withOwner(edit, readProfile: false);

    expect(
        result.toolResult?.errorMessage, 'assistant_personality_unavailable');
    expect((await store.read()).revision, previous.revision);
  });

  test('a second edit requires a new planning snapshot after a successful save',
      () async {
    await policy.saveExecutionMode(ToolExecutionMode.aggressive);
    final laterEdit = await withOwner((run) async {
      final firstEdit = await edit(run);
      expect(firstEdit.toolResult?.status, ToolExecutionStatus.success);
      return edit(run, replacement: nextText, stepId: 4);
    });

    expect(
        laterEdit.toolResult?.errorMessage, 'assistant_personality_conflict');
    expect((await store.read()).text, text);

    final refreshedEdit =
        await withOwner((run) => edit(run, replacement: nextText));
    expect(refreshedEdit.toolResult?.status, ToolExecutionStatus.success);
    expect((await store.read()).text, nextText);
  });

  test('approval from a former owner cannot save or grant edit permission',
      () async {
    final previous = await store.read();
    final invocation = await withOwner(propose);
    hasOwner = false;

    final result = await withOwner((run) => edit(
          run,
          invocation: invocation,
          explicitlyConfirmed: true,
          trustTool: true,
        ));

    expect(result.toolResult?.status, ToolExecutionStatus.failure);
    expect((await store.read()).revision, previous.revision);
    expect(await settings.getTrustedToolNames(), isNot(contains(name)));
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
