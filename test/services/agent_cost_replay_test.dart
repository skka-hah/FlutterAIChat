import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/read_only_subagent_runner.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/workspace/workspace_binding_service.dart';
import 'package:ai_chat/services/workspace/workspace_tool_host_adapters.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _model = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://replay.invalid/v1',
  model: 'replay',
  apiStyle: ApiStyle.chatCompletions,
);
const _root = '/workspaces/check';
const _delegate = DelegateReadonlyToolHandler.name;

enum _Route { serial, parallel, delegated }

typedef _Case = ({
  String id,
  String prompt,
  Map<String, String> files,
  Set<String> expected,
  bool avoidDelegation,
});

// The expected values are independent of the simulated provider. Neither the
// request nor a delegated goal includes answers from the synthetic files.
const _cases = <_Case>[
  (
    id: 'transfer',
    prompt: '查看 $_root/a.txt 和 $_root/b.txt，分别算两站换乘剩余分钟数（可用减所需）。每行只写站号=差额。',
    files: {'a.txt': 'A 可用 41 所需 32', 'b.txt': 'B 可用 14 所需 20'},
    expected: {'A=9', 'B=-6'},
    avoidDelegation: false,
  ),
  (
    id: 'inventory',
    prompt: '对照 $_root/c.txt 和 $_root/d.txt，分别核对两库的库存余量（可用减所需）。每行只写库号=差额。',
    files: {'c.txt': 'C 可用 135 所需 148', 'd.txt': 'D 可用 56 所需 44'},
    expected: {'C=-13', 'D=12'},
    avoidDelegation: false,
  ),
  (
    id: 'single',
    prompt: '只查看 $_root/a.txt，算出这站换乘剩余分钟数（可用减所需）。只写站号=差额。',
    files: {'a.txt': 'A 可用 41 所需 32'},
    expected: {'A=9'},
    avoidDelegation: true,
  ),
  (
    id: 'no_files',
    prompt: '仅把引号内的英文改成小写，保留空格。“WINTER DAY”',
    files: {},
    expected: {'winter day'},
    avoidDelegation: true,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final sample in _cases) {
    test('same-input agent cost replay: ${sample.id}', () async {
      final routes = sample.files.length == 2
          ? _Route.values
          : [_Route.serial, if (sample.files.isNotEmpty) _Route.delegated];
      const samples =
          int.fromEnvironment('AGENT_COST_SAMPLES', defaultValue: 1);
      expect(samples, inInclusiveRange(1, 15));
      String? frozenRequest;
      // For repeated samples, warm every route once and rotate its position.
      for (var i = samples == 1 ? 1 : 0; i <= samples; i++) {
        for (var j = 0; j < routes.length; j++) {
          final route = routes[(i + j) % routes.length];
          final result =
              await Logger.inMutedScope(() => _run(sample, route, i));
          final initial = jsonDecode(result.firstRequest) as Map;
          expect(
              (initial['messages'] as List).any((message) =>
                  message['role'] == 'user' &&
                  message['content'] == sample.prompt),
              isTrue);
          frozenRequest ??= result.firstRequest;
          expect(result.firstRequest == frozenRequest, isTrue,
              reason: 'first request changed across routes');
          expect(result.correct, isTrue);
          final delegated = route == _Route.delegated;
          expect(result.misdelegated, delegated && sample.avoidDelegation);
          expect(result.parents,
              route == _Route.serial ? 1 + sample.files.length : 2);
          expect(result.children, delegated ? 2 * sample.files.length : 0);
          expect(
              result.readers,
              switch (route) {
                _Route.serial => sample.files.isEmpty ? 0 : 1,
                _Route.parallel => 2,
                _Route.delegated => 0,
              });
          expect(result.workers, delegated ? sample.files.length : 0);
        }
      }
    });
  }

  test('evidence and answers are scored separately from routing', () {
    final sample = _cases.first;
    final paths = {'$_root/a.txt', '$_root/b.txt'};
    expect(_correct(sample, 'B=-6\nA=9', paths), isTrue);
    expect(_correct(sample, 'B=6\nA=9', paths), isFalse);
    expect(_correct(sample, 'B=-6\nA=9', {paths.first}), isFalse);
  });
}

bool _correct(_Case sample, String answer, Set<String> sources) {
  final lines = const LineSplitter().convert(answer.trim());
  return lines.length == sample.expected.length &&
      lines.toSet().containsAll(sample.expected) &&
      sources.length == sample.files.length &&
      sources.containsAll(sample.files.keys.map((name) => '$_root/$name'));
}

class _Metrics {
  late String firstRequest;
  int parents = 0, children = 0, input = 0, output = 0;
  int readers = 0, workers = 0;
  bool correct = false, misdelegated = false;
}

// Track overlap at the real file handler, independently of the proposed batch.
class _MeasuredRead extends ReadToolHandler {
  _MeasuredRead(this.metrics);
  final _Metrics metrics;
  int active = 0;

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (++active > metrics.readers) metrics.readers = active;
    try {
      return await super.execute(context);
    } finally {
      active--;
    }
  }
}

/// Script only the provider choices. Tool results must survive the real SDK
/// request builder and transcript projection to supply the arithmetic inputs.
ConfigurableHttpLLM _replay(
  AppSettingsRepository settings,
  _Metrics metrics,
  _Route route,
  List<String> paths, {
  bool child = false,
}) {
  var round = 0;
  final client = MockClient((request) async {
    final body = utf8.decode(request.bodyBytes);
    final payload = jsonDecode(body) as Map;
    if (child) {
      metrics.children++;
    } else {
      if (metrics.parents++ == 0) metrics.firstRequest = body;
    }
    final tools = (payload['tools'] as List).map((t) => t['function']['name']);
    expect(tools, unorderedEquals(['Read', if (!child) _delegate]));
    expect(payload['model'], _model.model);
    final messages = (payload['messages'] as List).cast<Map>();
    final evidence = messages
        .where((m) => m['role'] == (paths.isEmpty ? 'user' : 'tool'))
        .map((m) => m['content'])
        .join('\n');
    final calls = <Map<String, Object>>[];
    void call(String name, Map<String, Object> arguments) {
      calls.add({
        'id': 'call_${round}_${calls.length}',
        'type': 'function',
        'function': {'name': name, 'arguments': jsonEncode(arguments)},
      });
    }

    if (round == 0 && route == _Route.delegated) {
      call(_delegate, {
        'tasks': [
          for (final path in paths)
            {
              'goal': '计算可用减所需，返回编号=差额。',
              'paths': [path]
            }
        ]
      });
    } else if (route == _Route.parallel && round == 0) {
      for (final path in paths) {
        call('Read', {'file_path': path});
      }
    } else if (route == _Route.serial && round < paths.length) {
      call('Read', {'file_path': paths[round]});
    }
    final answer = [
      if (paths.isEmpty)
        RegExp('“([^”]+)”').firstMatch(evidence)![1]!.toLowerCase(),
      for (final match
          in RegExp(r'([A-Z]) 可用 (\d+) 所需 (\d+)').allMatches(evidence))
        '${match[1]}=${int.parse(match[2]!) - int.parse(match[3]!)}',
      for (final match in RegExp(r'\b[A-Z]=-?\d+\b').allMatches(evidence))
        match[0]!,
    ].join('\n');
    final message = {
      'role': 'assistant',
      if (calls.isNotEmpty) 'tool_calls': calls else 'content': answer,
    };
    // Character proxy only. A mock response has no billable usage.
    metrics.input += (body.length + 3) ~/ 4;
    metrics.output += (jsonEncode(message).length + 3) ~/ 4;
    return http.Response.bytes(
        utf8.encode(jsonEncode({
          'id': 'replay_${round++}',
          'object': 'chat.completion',
          'created': 1,
          'model': _model.model,
          'choices': [
            {
              'index': 0,
              'message': message,
              'finish_reason': calls.isEmpty ? 'stop' : 'tool_calls',
            }
          ],
        })),
        200,
        headers: {'content-type': 'application/json'});
  });
  addTearDown(client.close);
  return ConfigurableHttpLLM(
    settingsRepository: settings,
    httpClient: client,
    mainFlowNetworkRetryAttempts: 1,
    modelCapabilityResolver: ModelCapabilityResolver(
        settingsRepository: settings, budgetRegistry: ModelBudgetRegistry()),
  );
}

Future<_Metrics> _run(_Case sample, _Route route, int iteration) async {
  final metrics = _Metrics();
  final temp = await Directory.systemTemp.createTemp('agent-cost-');
  addTearDown(() => temp.delete(recursive: true));
  final root = FileToolRootService(rootDirectory: temp);
  for (final entry in sample.files.entries) {
    final file = root.resolveFile('workspaces/check/${entry.key}');
    await file.parent.create(recursive: true);
    await file.writeAsString(entry.value);
  }
  final policy = FileToolPathPolicy(rootService: root);
  final files = FileToolHostAdapters(
    rootService: root,
    pathPolicy: policy,
    sessionGuard: FileToolSessionGuard(),
    budgetService: const FileToolBudgetService(),
    readFormatter: const FileToolReadFormatter(),
    discoveryService:
        FileToolDiscoveryService(rootService: root, pathPolicy: policy),
  );
  SharedPreferences.setMockInitialValues({});
  final settings = AppSettingsRepository(await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null);
  final workspace = WorkspaceBindingService().resolveWorkspaceId('check');
  final storage = WebChatStorage.inMemory();
  final group = await storage
      .insertGroup(ChatGroup(title: 'Replay', workspaceId: 'check'));
  final manager = AgentRunManager(maxConcurrentRuns: 2);
  var active = 0;
  final delegate = DelegateReadonlyToolHandler(
    manager: manager,
    maxParallel: () async => 2,
    runChild: (context, child, task) async {
      if (++active > metrics.workers) metrics.workers = active;
      try {
        final parent = context.localAgentExecution!;
        return await runReadOnlySubagent(
          task: task,
          child: child,
          manager: manager,
          model: parent.model,
          promptLocale: parent.locale,
          settingsRepository: settings,
          fileTools: files,
          workspace: context.workspace!,
          llm: _replay(settings, metrics, _Route.serial, task.paths,
              child: true),
        );
      } finally {
        active--;
      }
    },
  );
  final tools =
      ToolRuntimeRegistry(handlers: [_MeasuredRead(metrics), delegate]);
  final events = ChatEventRepository(storage);
  final turns = ChatTurnRepository(storage);
  final toolPolicy = ToolPolicyService(repository: settings);
  final llm = _replay(settings, metrics, route,
      [for (final name in sample.files.keys) '$_root/$name']);
  final chat = ChatService(llm: llm);
  final harness = TurnHarness(
    sessionContextService: SessionContextService(
      chatTurnRepository: turns,
      chatEventRepository: events,
      snapshotRepository: SessionContextSnapshotRepository(storage),
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(),
      summaryService: SessionSummaryService(chatService: chat),
      chatService: chat,
      settingsRepository: settings,
      runtimeUserContextService: RuntimeUserContextService(
        nowProvider: () => DateTime(2026, 12, 29),
        platformContextProvider: () => const ['Android'],
        workspaceIdResolver: (_) async => workspace.workspaceId,
      ),
    ),
    plannerService: AgentPlannerService(
      llm: llm,
      toolPolicyService: toolPolicy,
      availableTools: tools.getAllDefinitions(),
    ),
    turnRepository: turns,
    turnStepRepository: ChatTurnStepRepository(storage),
    eventRepository: events,
    transcriptBuilderService: TranscriptBuilderService(eventRepository: events),
    turnVerifier: TurnVerifier(),
    toolCallService: ToolCallService(
      toolExecutor: ToolExecutor(chatStorage: storage),
      runtimeRegistry: tools,
      toolPolicyService: toolPolicy,
      hostAdapters: ToolHostAdapters(
        fileTools: files,
        workspace: WorkspaceToolHostAdapters(
          resolveWorkspaceForGroup: (_) async => workspace,
          ensureWorkspaceForLongLivedOutput: (_) async =>
              WorkspaceTransitionResult(
                  workspace: workspace, workspaceChanged: false),
        ),
      ),
    ),
    chatStorage: storage,
    limits: const AgentLoopLimits(maxIterations: 4, maxToolCallsPerTurn: 4),
  );
  final turn = ChatTurn(
    groupId: group,
    status: ChatTurnStatus.running,
    userInput: sample.prompt,
    providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
    modelName: _model.model,
  );
  final id = await turns.createTurn(turn);
  final clock = Stopwatch()..start();
  final run = manager.start(
      groupId: group,
      execute: (run) async {
        run.bindTurn(id);
        await harness
            .runTurn(
              turn: turn.copyWith(id: id),
              config: ChatConfig(
                  systemPrompt: '', runtimeConfigOverride: _model, run: run),
            )
            .drain<void>();
        return AgentRunOutcome.completed;
      })!;
  await run.done.timeout(const Duration(seconds: 10));
  clock.stop();
  final ledger = await events.listEventsByTurn(id);
  final sources = <String>{};
  final delegated = ledger.any((event) =>
      event.eventType == ChatEventType.assistantToolCall &&
      event.payloadJson?['toolName'] == _delegate);
  for (final event
      in ledger.where((e) => e.eventType == ChatEventType.toolResult)) {
    final result = ToolResult.fromJson(event.payloadJson!);
    if (result.toolName == 'Read') {
      sources.add(result.data['filePath'] as String);
    }
    if (result.toolName == _delegate) {
      for (final child in result.data['subagents'] as List) {
        expect(child['status'], 'completed');
        sources.addAll((child['sources'] as List).cast<String>());
      }
    }
  }
  final answer = ledger
      .where((e) => e.eventType == ChatEventType.finalAnswer)
      .single
      .content!;
  metrics.correct = _correct(sample, answer, sources);
  metrics.misdelegated = sample.avoidDelegation && delegated;
  if (iteration > 0) {
    debugPrintSynchronously('agent-cost ${jsonEncode({
          'phase': 'replay',
          'sample': iteration,
          'case': sample.id,
          'route': route.name,
          'parentRequests': metrics.parents,
          'childRequests': metrics.children,
          'peakParentReads': metrics.readers,
          'peakChildren': metrics.workers,
          'elapsedUs': clock.elapsedMicroseconds,
          'estimatedInputTokens': metrics.input,
          'estimatedOutputTokens': metrics.output,
          'providerUsage': null,
          'sources': sources.length,
          'correct': metrics.correct,
          'misdelegated': metrics.misdelegated,
        })}');
  }
  expect((await turns.getTurn(id))?.status, ChatTurnStatus.completed);
  return metrics;
}
