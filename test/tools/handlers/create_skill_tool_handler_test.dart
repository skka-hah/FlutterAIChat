import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/skill/github_skill_source.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/skills/github_skill_source_resolver.dart';
import 'package:ai_chat/services/skills/skill_installer_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_skill_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

const _groupId = 3;
const _turnId = 7;
const _callId = 'skill-call-1';
const _arguments = {
  'name': 'review-deadlines',
  'description': 'Review dates that affect a delivery.',
  'instructions': 'List the dates in order and identify missing owners.',
};

void main() {
  late Directory root;
  late SkillStorageService storage;
  late AgentRunManager runs;
  late AgentRun run;
  late Completer<AgentRunOutcome> finish;
  late CreateSkillToolHandler handler;
  late Set<String> approvals;
  var guardChecks = 0;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('create-skill-');
    storage = SkillStorageService(rootDirectoryProvider: () async => root);
    runs = AgentRunManager(maxConcurrentRuns: 1);
    finish = Completer<AgentRunOutcome>();
    final started = Completer<void>();
    run = runs.start(
      groupId: _groupId,
      execute: (run) {
        run.bindTurn(_turnId);
        started.complete();
        return finish.future;
      },
    )!;
    await started.future;
    approvals = {_callId};
    guardChecks = 0;
    handler = CreateSkillToolHandler(
      installer: SkillInstallerService(
        storageService: storage,
        sourceResolver: const GitHubSkillSourceResolver(),
        fetcher: const _UnusedFetcher(),
      ),
      consumeApproval: (context) {
        guardChecks++;
        return identical(runs.mainTurnForGroup(context.groupId),
                context.localAgentExecution?.run) &&
            approvals.remove(context.callId);
      },
    );
  });

  tearDown(() async {
    if (!finish.isCompleted) finish.complete(AgentRunOutcome.completed);
    await run.done;
    await root.delete(recursive: true);
  });

  ToolExecutionContext context({
    Map<String, dynamic> arguments = _arguments,
    bool confirmed = true,
    bool owner = true,
    String? callId = _callId,
  }) =>
      ToolExecutionContext(
        groupId: _groupId,
        toolName: CreateSkillToolHandler.name,
        arguments: arguments,
        history: const [],
        now: DateTime(2030),
        explicitlyConfirmed: confirmed,
        callId: callId,
        localAgentExecution: owner
            ? (
                run: run,
                turnId: _turnId,
                model: const LLMConfig(
                    apiKey: '',
                    apiUrl: 'https://fixture.invalid',
                    model: 'fixture'),
                locale: PromptLocale.english,
              )
            : null,
      );

  test('requires approval and accepts only bounded normalized Skill fields',
      () async {
    expect(handler.definition.requiresExplicitApproval, isTrue);
    expect(handler.definition.resolvedArgumentSchema.required,
        unorderedEquals(_arguments.keys));

    final valid = await handler.normalizeArguments(
      rawArguments: {
        ..._arguments,
        'description': ' ${_arguments['description']} ',
        'instructions': ' First.\r\nSecond. ',
      },
      userMessage: '把这个流程保存成之后可以复用的技能',
      history: const [],
      now: DateTime(2030),
    );
    expect(valid.isValid, isTrue);
    expect(valid.normalizedArguments,
        {..._arguments, 'instructions': 'First.\nSecond.'});

    for (final invalid in [
      {..._arguments, 'name': '../outside'},
      {..._arguments, 'name': 'CON'},
      {..._arguments, 'name': 'nul'},
      {..._arguments, 'name': 'double--dash'},
      {..._arguments, 'name': 'x' * (LocalSkillDraft.maxNameLength + 1)},
      {..._arguments, 'description': 'metadata\n---\nuser-invocable: false'},
      {
        ..._arguments,
        'description': 'x' * (LocalSkillDraft.maxDescriptionLength + 1)
      },
      {..._arguments, 'instructions': '   '},
      {..._arguments, 'instructions': 'x\u0000y'},
      {
        ..._arguments,
        'instructions': 'x' * (LocalSkillDraft.maxInstructionsLength + 1)
      },
      {
        ..._arguments,
        'files': {'extra.txt': 'content'}
      },
    ]) {
      final result = await handler.normalizeArguments(
        rawArguments: invalid,
        userMessage: '',
        history: const [],
        now: DateTime(2030),
      );
      expect(result.errorCode, 'invalid_skill_draft',
          reason: invalid.keys.join(','));
    }
    expect(await root.list().isEmpty, isTrue);
  });

  test('unconfirmed, unowned and missing-call executions never access storage',
      () async {
    for (final attempt in [
      context(confirmed: false),
      context(owner: false),
      context(callId: null),
    ]) {
      final result = await handler.execute(attempt);
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'skill_confirmation_required');
      expect(result.data, isEmpty);
    }
    expect(guardChecks, 0);
    expect(await root.list().isEmpty, isTrue);
  });

  test('publishes once and exposes only the local identity and command',
      () async {
    final result = await handler.execute(context());
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data,
        {'skillId': 'review-deadlines', 'command': '/review-deadlines'});
    expect(guardChecks, 1);

    final stale = await handler.execute(
        context(arguments: {..._arguments, 'name': 'a-different-draft'}));
    expect(stale.errorMessage, 'skill_confirmation_required');
    expect(stale.data, isEmpty);
    expect(guardChecks, 2);
    expect(await (await storage.installedSkillsDirectory()).list().length, 1);
  });

  test('a finished owner cannot publish with a previously valid approval',
      () async {
    finish.complete(AgentRunOutcome.completed);
    await run.done;

    final stale = await handler.execute(context());
    expect(stale.errorMessage, 'skill_confirmation_required');
    expect(guardChecks, 0);
    expect(await root.list().isEmpty, isTrue);
  });
}

class _UnusedFetcher implements SkillSourceFetcher {
  const _UnusedFetcher();

  @override
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source) =>
      throw StateError('Local authoring must run offline');
}
