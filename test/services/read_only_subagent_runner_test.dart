import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/read_only_subagent_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _workspace = ResolvedWorkspace(
    workspaceId: 'scope', isDefault: false, fileRoot: '/workspaces/scope');
const _model = LLMConfig(
    apiKey: 'fixture', apiUrl: 'https://example.org/v1', model: 'fixture');
const _first = '/workspaces/scope/first.txt';
const _second = '/workspaces/scope/nested/second.txt';
const _outside = '/workspaces/other/secret.txt';

void main() {
  late FileToolRootService root;
  late AppSettingsRepository settings;
  late AgentRunManager manager;
  late FileToolHostAdapters files;

  Future<File> fixture(String path, String text) async {
    final file = root.resolveFile(path.substring(1));
    await file.parent.create(recursive: true);
    return file.writeAsString(text);
  }

  ({AgentRun run, Future<ReadOnlySubagentResult> result}) start(
      _Planner planner, List<String> paths) {
    late ReadOnlySubagentResult result;
    final run = manager.startDetached(execute: (child) async {
      result = await runReadOnlySubagent(
        task: ReadOnlySubagentTask(
          goal: 'Find the two requested facts.',
          context: 'Only the delegated note excerpts are relevant.',
          paths: paths,
        ),
        child: child,
        manager: manager,
        model: _model,
        promptLocale: PromptLocale.english,
        settingsRepository: settings,
        fileTools: files,
        workspace: _workspace,
        llm: planner,
      );
      return AgentRunOutcome.completed;
    });
    return (run: run, result: run.done.then((_) => result));
  }

  setUp(() async {
    final folder = await Directory.systemTemp.createTemp('subagent-runner-');
    addTearDown(() => folder.delete(recursive: true));
    root = FileToolRootService(rootDirectory: folder);
    final policy = FileToolPathPolicy(rootService: root);
    files = FileToolHostAdapters(
      rootService: root,
      pathPolicy: policy,
      sessionGuard: FileToolSessionGuard(),
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService:
          FileToolDiscoveryService(rootService: root, pathPolicy: policy),
    );
    manager = AgentRunManager(maxConcurrentRuns: 1);
    SharedPreferences.setMockInitialValues({});
    settings = AppSettingsRepository(await SharedPreferences.getInstance());
  });

  test('real harness replays two scoped Reads before a bounded result',
      () async {
    await fixture(_first, 'metal blue');
    await fixture(_second, 'glass red');
    final planner = _Planner((round, tools, context) async {
      expect(tools, ['Read']);
      expect(context, contains('Only the delegated note excerpts'));
      switch (round) {
        case 1:
          expect(context, isNot(contains('metal blue')));
          return _read(_first, 'first');
        case 2:
          expect(context, contains('metal blue'));
          expect(context, isNot(contains('glass red')));
          return _read(_second, 'second');
        default:
          expect(context, contains('glass red'));
          return _answer('metal blue and glass red ${'文' * 2050}');
      }
    });

    final result = await start(planner, [_first, _second]).result;

    expect(result.status, 'completed');
    expect(result.sources, [_first, _second]);
    expect(result.answer, startsWith('metal blue and glass red'));
    expect(result.answer.runes.length, 2000);
    expect(planner.rounds, 3);
    expect(planner.runtimeConfig, same(_model));
    expect(files.sessionGuard.hasSeen(_first), isFalse);
  });

  test('unlisted path and a live Read block do not disclose bytes', () async {
    await fixture(_first, 'allowed but newly blocked');
    await fixture(_outside, 'unrelated workspace secret');
    final planner = _Planner((round, tools, context) async {
      expect(context, isNot(contains('unrelated workspace secret')));
      expect(context, isNot(contains('allowed but newly blocked')));
      switch (round) {
        case 1:
          return _read(_outside, 'outside');
        case 2:
          expect(context, contains('subagent_read_outside_scope'));
          await settings.addBlockedToolName('Read');
          return _read(_first, 'blocked');
        default:
          expect(tools, isEmpty);
          return _answer('No file was read.');
      }
    });

    final result = await start(planner, [_first]).result;
    expect(result.status, 'completed');
    expect(result.sources, isEmpty);
  });

  test('a symlink parent in the delegated scope is rejected before planning',
      () async {
    final outside = await fixture(_outside, 'unrelated workspace secret');
    final scopedFile = await fixture(_first, 'scope folder');
    await Link('${scopedFile.parent.path}${Platform.pathSeparator}alias')
        .create(outside.parent.path);
    final planner = _Planner((_, __, ___) async => _answer('Unexpected'));

    final result =
        await start(planner, ['/workspaces/scope/alias/secret.txt']).result;
    expect(result.status, 'failed');
    expect(result.sources, isEmpty);
    expect(planner.rounds, 0);
  }, skip: Platform.isWindows);

  test('a parallel proposal cannot perform more than two file reads', () async {
    final paths = [_first, _second, '/workspaces/scope/third.txt'];
    for (final (index, path) in paths.indexed) {
      await fixture(path, 'fact $index');
    }
    final planner = _Planner((round, _, __) async {
      expect(round, 1);
      return ModelTurnDecision(
        toolCalls: [
          for (final (index, path) in paths.indexed)
            ModelToolCall(
              providerCallId: 'batch-$index',
              toolName: 'Read',
              arguments: {'file_path': path},
              sequence: index,
            ),
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false,
      );
    });

    final result = await start(planner, paths).result;
    expect(result.status, 'failed');
    expect(result.sources, hasLength(2));
    expect(result.sources, everyElement(isIn(paths)));
    expect(planner.rounds, 1);
  });

  test('cancellation settles without using the pending model result', () async {
    final started = Completer<void>();
    final response = Completer<ModelTurnDecision>();
    final planner = _Planner((_, tools, __) {
      expect(tools, isEmpty);
      started.complete();
      return response.future;
    });
    final attempt = start(planner, const []);
    await started.future;

    manager.cancel(attempt.run.runId);
    final result = await attempt.result.timeout(const Duration(seconds: 2));
    response.complete(_answer('Late answer'));

    expect(result.status, 'cancelled');
    expect(result.answer, isEmpty);
    expect(result.sources, isEmpty);
  });

  testWidgets('the 18-second deadline cancels a stalled child', (tester) async {
    final started = Completer<void>();
    final response = Completer<ModelTurnDecision>();
    final planner = _Planner((_, __, ___) {
      started.complete();
      return response.future;
    });
    final attempt = start(planner, const []);
    await tester.pump();
    expect(started.isCompleted, isTrue);
    await tester.pump(const Duration(seconds: 17));
    expect(attempt.run.isCancellationRequested, isFalse);

    await tester.pump(const Duration(seconds: 1));
    final result = await attempt.result;
    expect(attempt.run.isCancellationRequested, isTrue);
    expect(result.status, 'timed_out');
    expect(result.answer, isEmpty);
    response.complete(_answer('Late response'));
    await tester.pump();
  });
}

ModelTurnDecision _read(String path, String id) => ModelTurnDecision(
      toolCalls: [
        ModelToolCall(
          providerCallId: id,
          toolName: 'Read',
          arguments: {'file_path': path},
          sequence: 0,
        ),
      ],
      assistantMessage: null,
      providerState: const {},
      isTerminal: false,
    );

ModelTurnDecision _answer(String answer) => ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: answer,
      providerState: const {},
      isTerminal: true,
    );

class _Planner extends BaseLLM {
  _Planner(this.decide);

  final Future<ModelTurnDecision> Function(
      int round, List<String> tools, String transcript) decide;
  int rounds = 0;
  LLMConfig? runtimeConfig;

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) {
    runtimeConfig = config.runtimeConfigOverride;
    return decide(
      ++rounds,
      availableTools.map((tool) => tool.name).toList(),
      carriers.whereType<SyntheticCarrier>().map((c) => c.content).join('\n'),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
