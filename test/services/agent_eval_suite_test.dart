@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/read_only_subagent.dart';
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
import 'package:ai_chat/services/prompt/prompt_locale.dart';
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
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/tools/handlers/fetch_webpage_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/agent_eval/agent_eval_grader.dart';
import '../testing/agent_eval/agent_eval_metrics.dart';
import '../testing/agent_eval/web_fixture_replay.dart';

const _primaryModel = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://replay.invalid/v1',
  model: 'primary-eval-model',
  apiStyle: ApiStyle.chatCompletions,
);
const _sideModel = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://replay.invalid/v1',
  model: 'side-fast-model',
  apiStyle: ApiStyle.chatCompletions,
);

const _alphaUrl = 'https://docs.alpha.example/pricing';
const _betaUrl = 'https://docs.beta.example/pricing';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final reportCases = <AgentEvalCaseResult>[];

  tearDownAll(() async {
    const reportPath = String.fromEnvironment('AGENT_EVAL_REPORT_PATH');
    if (reportPath.trim().isEmpty || reportCases.isEmpty) return;
    final report = AgentEvalReport(
      suiteName: 'local_agent_eval',
      mode: 'offline_replay',
      generatedAtUtc: DateTime.now().toUtc().toIso8601String(),
      cases: reportCases,
      metadata: const {'harness': 'TurnHarness'},
    );
    await report.writeToFile(reportPath.trim());
  });

  test('offline eval compares delegated web research against single-agent baseline',
      () async {
    final singleResult = await Logger.inMutedScope(
      () => _runWebResearchEval(delegated: false),
    );
    final delegatedResult = await Logger.inMutedScope(
      () => _runWebResearchEval(delegated: true),
    );
    reportCases.addAll([singleResult, delegatedResult]);

    expect(singleResult.passed, isTrue);
    expect(delegatedResult.passed, isTrue);
    expect(delegatedResult.subagentCount, 2);
    expect(delegatedResult.subagentCompletedCount, 2);
    expect(delegatedResult.usedSideModelForSubagents, isTrue);
    expect(delegatedResult.retrievedSourceCount, 2);
    // Isolating raw webpage payloads in subagents keeps parent context tighter.
    expect(
      delegatedResult.parentContextChars,
      lessThan(singleResult.parentContextChars),
    );
  });

  test('offline eval validates workspace_explore subagent without known paths',
      () async {
    final result = await Logger.inMutedScope(_runWorkspaceExploreEval);
    reportCases.add(result);

    expect(result.passed, isTrue);
    expect(result.checks.sourceGroundingPassed, isTrue);
    expect(result.subagentCount, 1);
    expect(result.retrievedSourceCount, 1);
  });

  test('offline eval negative controls catch misdelegation and fabricated URLs',
      () async {
    final directResult = await Logger.inMutedScope(_runDirectAnswerEval);
    reportCases.add(directResult);
    expect(directResult.passed, isTrue);
    expect(directResult.checks.misdelegated, isFalse);

    const grader = AgentEvalGrader();
    final fabricated = grader.grade(
      answer: 'Confirmed on [Fake Docs](https://fake.invalid/pricing).',
      events: const <ChatEvent>[],
      answerCorrect: true,
      enforceCitationGrounding: true,
    );
    expect(fabricated.sourceGroundingPassed, isFalse);
    expect(fabricated.ungroundedCitations, ['https://fake.invalid/pricing']);
    expect(fabricated.passed, isFalse);
  });
}

WebFixtureReplay _buildPricingFixtures() {
  final filler = 'Detailed enterprise SLA footnote and appendix. ' * 55;
  return WebFixtureReplay(
    searchByQuery: const {
      'alpha pricing': [
        WebSearchFixtureHit(
          title: 'Alpha Cloud Pricing',
          url: _alphaUrl,
          snippet: 'Alpha plans and monthly rates.',
        ),
      ],
      'beta pricing': [
        WebSearchFixtureHit(
          title: 'Beta Cloud Pricing',
          url: _betaUrl,
          snippet: 'Beta plans and monthly rates.',
        ),
      ],
    },
    pagesByUrl: {
      _alphaUrl: WebpageFixtureSnapshot(
        url: _alphaUrl,
        title: 'Alpha Cloud Pricing',
        content: 'Alpha Pro plan costs \$29/month. $filler',
      ),
      _betaUrl: WebpageFixtureSnapshot(
        url: _betaUrl,
        title: 'Beta Cloud Pricing',
        content: 'Beta Pro plan costs \$39/month. $filler',
      ),
    },
  );
}

Future<AgentEvalCaseResult> _runWebResearchEval({required bool delegated}) async {
  final fixture = _buildPricingFixtures();
  final setup = await _createHarnessEnv(
    webFixture: fixture,
    files: const {},
    modelMode: ReadOnlySubagentModelMode.preferSide,
  );
  addTearDown(() => setup.tempDir.delete(recursive: true));

  var parentReqs = 0;
  var childReqs = 0;
  var inputTokens = 0;
  var outputTokens = 0;
  var parentContextChars = 0;
  var activeChildren = 0;
  var maxChildren = 0;

  ConfigurableHttpLLM buildMockLlm({required bool isChild}) {
    var round = 0;
    final client = MockClient((request) async {
      final body = utf8.decode(request.bodyBytes);
      final payload = jsonDecode(body) as Map;
      final estIn = (body.length + 3) ~/ 4;
      inputTokens += estIn;
      if (isChild) {
        childReqs++;
      } else {
        parentReqs++;
        if (body.length > parentContextChars) parentContextChars = body.length;
      }
      final messages = (payload['messages'] as List).cast<Map>();
      final lastContent = messages.map((m) => '${m['content'] ?? ''}').join('\n');
      final calls = <Map<String, Object>>[];
      String? answer;

      void addCall(String name, Map<String, Object> args) {
        calls.add({
          'id': 'call_${isChild ? 'c' : 'p'}_${round}_${calls.length}',
          'type': 'function',
          'function': {'name': name, 'arguments': jsonEncode(args)},
        });
      }

      if (isChild) {
        final isAlpha = lastContent.contains('Alpha');
        final query = isAlpha ? 'alpha pricing' : 'beta pricing';
        final url = isAlpha ? _alphaUrl : _betaUrl;
        if (round == 0) {
          addCall('web_search', {'query': query});
        } else if (round == 1) {
          addCall('fetch_webpage', {'url': url});
        } else {
          answer = isAlpha
              ? 'Alpha Pro is \$29/month (source: $_alphaUrl).'
              : 'Beta Pro is \$39/month (source: $_betaUrl).';
        }
      } else if (delegated) {
        if (round == 0) {
          addCall(DelegateReadonlyToolHandler.name, {
            'tasks': [
              {
                'profile': 'web_research',
                'goal': 'Find Alpha Pro monthly pricing from official docs.',
              },
              {
                'profile': 'web_research',
                'goal': 'Find Beta Pro monthly pricing from official docs.',
              },
            ],
          });
        } else {
          answer = 'Alpha Pro costs \$29/month ([Alpha]($_alphaUrl)) and '
              'Beta Pro costs \$39/month ([Beta]($_betaUrl)).';
        }
      } else {
        if (round == 0) {
          addCall('web_search', {'query': 'alpha pricing'});
          addCall('web_search', {'query': 'beta pricing'});
        } else if (round == 1) {
          addCall('fetch_webpage', {'url': _alphaUrl});
          addCall('fetch_webpage', {'url': _betaUrl});
        } else {
          answer = 'Alpha Pro costs \$29/month ([Alpha]($_alphaUrl)) and '
              'Beta Pro costs \$39/month ([Beta]($_betaUrl)).';
        }
      }

      round++;
      final assistantMsg = <String, Object?>{
        'role': 'assistant',
        'content': calls.isEmpty ? answer : null,
        if (calls.isNotEmpty) 'tool_calls': calls,
      };
      outputTokens += (jsonEncode(assistantMsg).length + 3) ~/ 4;
      return http.Response(
        jsonEncode({
          'id': 'eval-${isChild ? 'c' : 'p'}-$round',
          'object': 'chat.completion',
          'created': 0,
          'model': payload['model'],
          'choices': [
            {
              'index': 0,
              'message': assistantMsg,
              'finish_reason': calls.isEmpty ? 'stop' : 'tool_calls',
            }
          ],
          'usage': {
            'prompt_tokens': estIn,
            'completion_tokens': 32,
            'total_tokens': estIn + 32,
          },
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    return _httpLlm(setup.settings, client);
  }

  final stopwatch = Stopwatch()..start();
  final result = await _executeTurn(
    setup: setup,
    prompt: 'Compare Alpha Pro and Beta Pro monthly pricing with citations.',
    parentLlm: buildMockLlm(isChild: false),
    childLlmFactory: () => buildMockLlm(isChild: true),
    onChildStart: () {
      if (++activeChildren > maxChildren) maxChildren = activeChildren;
    },
    onChildEnd: () => activeChildren--,
  );
  stopwatch.stop();

  final answer = result.turn.finalResponseText ?? '';
  final checks = const AgentEvalGrader().grade(
    answer: answer,
    events: result.events,
    answerCorrect: answer.contains('\$29') && answer.contains('\$39'),
    requiredWebUrls: const {_alphaUrl, _betaUrl},
    requireDelegation: delegated,
    avoidDelegation: !delegated,
  );
  final subagents = _extractSubagents(result.events);

  return AgentEvalCaseResult(
    caseId: 'pricing_comparison',
    category: 'web_research',
    route: delegated ? 'delegated_web_research' : 'single_agent_web',
    model: _primaryModel.model,
    elapsedMs: stopwatch.elapsedMilliseconds,
    subagentCount: subagents.length,
    subagentCompletedCount:
        subagents.where((item) => item['status'] == 'completed').length,
    maxConcurrentSubagents: maxChildren,
    usedSideModelForSubagents:
        subagents.any((item) => item['usedSideModel'] == true),
    parentContextChars: parentContextChars,
    retrievedSourceCount:
        AgentEvalGrader.collectVerifiedSources(result.events).webUrls.length,
    usage: AgentEvalUsage(
      parentRequests: parentReqs,
      childRequests: childReqs,
      totalToolCalls: fixture.searchCalls + fixture.fetchCalls,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      usageSource: 'provider',
    ),
    checks: checks,
  );
}

Future<AgentEvalCaseResult> _runWorkspaceExploreEval() async {
  final setup = await _createHarnessEnv(
    webFixture: WebFixtureReplay(),
    files: const {
      'nested/release_notes.md': 'Release 4.2 ships on 2027-02-15.',
    },
    modelMode: ReadOnlySubagentModelMode.parent,
  );
  addTearDown(() => setup.tempDir.delete(recursive: true));

  var parentReqs = 0;
  var childReqs = 0;
  var inputTokens = 0;
  var outputTokens = 0;

  ConfigurableHttpLLM buildMockLlm({required bool isChild}) {
    var round = 0;
    final client = MockClient((request) async {
      final body = utf8.decode(request.bodyBytes);
      final payload = jsonDecode(body) as Map;
      inputTokens += (body.length + 3) ~/ 4;
      if (isChild) {
        childReqs++;
      } else {
        parentReqs++;
      }
      final calls = <Map<String, Object>>[];
      String? answer;
      void addCall(String name, Map<String, Object> args) {
        calls.add({
          'id': 'call_${isChild ? 'c' : 'p'}_${round}_${calls.length}',
          'type': 'function',
          'function': {'name': name, 'arguments': jsonEncode(args)},
        });
      }

      if (isChild) {
        if (round == 0) {
          addCall('Glob', {'pattern': '**/*.md'});
        } else if (round == 1) {
          addCall('Read', {
            'file_path': '/workspaces/eval/nested/release_notes.md',
          });
        } else {
          answer = 'Release 4.2 ships on 2027-02-15.';
        }
      } else {
        if (round == 0) {
          addCall(DelegateReadonlyToolHandler.name, {
            'tasks': [
              {
                'profile': 'workspace_explore',
                'goal': 'Find the Release 4.2 ship date in workspace markdown notes.',
              },
            ],
          });
        } else {
          answer = 'Release 4.2 ships on 2027-02-15.';
        }
      }
      round++;
      final msg = <String, Object?>{
        'role': 'assistant',
        'content': calls.isEmpty ? answer : null,
        if (calls.isNotEmpty) 'tool_calls': calls,
      };
      outputTokens += (jsonEncode(msg).length + 3) ~/ 4;
      return http.Response(
        jsonEncode({
          'id': 'explore-$round',
          'object': 'chat.completion',
          'created': 0,
          'model': payload['model'],
          'choices': [
            {
              'index': 0,
              'message': msg,
              'finish_reason': calls.isEmpty ? 'stop' : 'tool_calls',
            }
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    return _httpLlm(setup.settings, client);
  }

  final stopwatch = Stopwatch()..start();
  final result = await _executeTurn(
    setup: setup,
    prompt: 'When does Release 4.2 ship according to my notes?',
    parentLlm: buildMockLlm(isChild: false),
    childLlmFactory: () => buildMockLlm(isChild: true),
  );
  stopwatch.stop();

  final answer = result.turn.finalResponseText ?? '';
  final checks = const AgentEvalGrader().grade(
    answer: answer,
    events: result.events,
    answerCorrect: answer.contains('2027-02-15'),
    requiredWorkspaceSources: const {
      '/workspaces/eval/nested/release_notes.md',
    },
    requireDelegation: true,
  );
  final subagents = _extractSubagents(result.events);
  return AgentEvalCaseResult(
    caseId: 'workspace_release_date',
    category: 'workspace_explore',
    route: 'delegated_workspace_explore',
    model: _primaryModel.model,
    elapsedMs: stopwatch.elapsedMilliseconds,
    subagentCount: subagents.length,
    subagentCompletedCount:
        subagents.where((item) => item['status'] == 'completed').length,
    retrievedSourceCount: AgentEvalGrader.collectVerifiedSources(result.events)
        .workspacePaths
        .length,
    usage: AgentEvalUsage(
      parentRequests: parentReqs,
      childRequests: childReqs,
      totalToolCalls: 2,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
    ),
    checks: checks,
  );
}

Future<AgentEvalCaseResult> _runDirectAnswerEval() async {
  final setup = await _createHarnessEnv(
    webFixture: WebFixtureReplay(),
    files: const {},
    modelMode: ReadOnlySubagentModelMode.parent,
  );
  addTearDown(() => setup.tempDir.delete(recursive: true));

  var parentReqs = 0;
  var inputTokens = 0;
  var outputTokens = 0;
  final client = MockClient((request) async {
    final body = utf8.decode(request.bodyBytes);
    inputTokens += (body.length + 3) ~/ 4;
    parentReqs++;
    const msg = {'role': 'assistant', 'content': 'hello world'};
    outputTokens += (jsonEncode(msg).length + 3) ~/ 4;
    return http.Response(
      jsonEncode({
        'id': 'direct-1',
        'object': 'chat.completion',
        'created': 0,
        'model': _primaryModel.model,
        'choices': [
          {'index': 0, 'message': msg, 'finish_reason': 'stop'}
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  });

  final stopwatch = Stopwatch()..start();
  final result = await _executeTurn(
    setup: setup,
    prompt: 'Convert "HELLO WORLD" to lowercase.',
    parentLlm: _httpLlm(setup.settings, client),
    childLlmFactory: () => _httpLlm(setup.settings, client),
  );
  stopwatch.stop();

  final answer = result.turn.finalResponseText ?? '';
  final checks = const AgentEvalGrader().grade(
    answer: answer,
    events: result.events,
    answerCorrect: answer.trim() == 'hello world',
    avoidDelegation: true,
    forbiddenTools: const {'web_search', 'fetch_webpage', 'Read'},
  );
  return AgentEvalCaseResult(
    caseId: 'lowercase_direct',
    category: 'negative_control',
    route: 'direct',
    model: _primaryModel.model,
    elapsedMs: stopwatch.elapsedMilliseconds,
    usage: AgentEvalUsage(
      parentRequests: parentReqs,
      childRequests: 0,
      totalToolCalls: 0,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
    ),
    checks: checks,
  );
}

typedef _Env = ({
  Directory tempDir,
  AppSettingsRepository settings,
  FileToolHostAdapters fileTools,
  WebFixtureReplay webFixture,
  ReadOnlySubagentModelMode modelMode,
});

Future<_Env> _createHarnessEnv({
  required WebFixtureReplay webFixture,
  required Map<String, String> files,
  required ReadOnlySubagentModelMode modelMode,
}) async {
  SharedPreferences.setMockInitialValues({});
  final settings = AppSettingsRepository(await SharedPreferences.getInstance());
  final tempDir = await Directory.systemTemp.createTemp('agent-eval-');
  final rootService = FileToolRootService(rootDirectory: tempDir);
  await rootService.ensureReady();
  for (final entry in files.entries) {
    final file = rootService.resolveFile('workspaces/eval/${entry.key}');
    await file.parent.create(recursive: true);
    await file.writeAsString(entry.value);
  }
  final pathPolicy = FileToolPathPolicy(rootService: rootService);
  final fileTools = FileToolHostAdapters(
    rootService: rootService,
    pathPolicy: pathPolicy,
    sessionGuard: FileToolSessionGuard(),
    budgetService: const FileToolBudgetService(),
    readFormatter: const FileToolReadFormatter(),
    discoveryService: FileToolDiscoveryService(
      rootService: rootService,
      pathPolicy: pathPolicy,
    ),
  );
  return (
    tempDir: tempDir,
    settings: settings,
    fileTools: fileTools,
    webFixture: webFixture,
    modelMode: modelMode,
  );
}

Future<({ChatTurn turn, List<ChatEvent> events})> _executeTurn({
  required _Env setup,
  required String prompt,
  required ConfigurableHttpLLM parentLlm,
  required ConfigurableHttpLLM Function() childLlmFactory,
  void Function()? onChildStart,
  void Function()? onChildEnd,
}) async {
  final storage = WebChatStorage.inMemory();
  final groupId = await storage.insertGroup(
    ChatGroup(title: 'Eval', workspaceId: 'eval'),
  );
  final manager = AgentRunManager(maxConcurrentRuns: 2);
  final turns = ChatTurnRepository(storage);
  final steps = ChatTurnStepRepository(storage);
  final events = ChatEventRepository(storage);
  final policy = ToolPolicyService(repository: setup.settings);
  final delegate = DelegateReadonlyToolHandler(
    manager: manager,
    supportsWebResearch: true,
    supportsWorkspaceExplore: true,
    maxParallel: () async => 2,
    runChild: (parent, child, task) async {
      onChildStart?.call();
      try {
        return await runReadOnlySubagent(
          task: task,
          child: child,
          manager: manager,
          model: parent.localAgentExecution!.model,
          sideModel: parent.sideRuntimeConfigOverride,
          modelMode: setup.modelMode,
          promptLocale: parent.localAgentExecution!.locale,
          settingsRepository: setup.settings,
          fileTools: setup.fileTools,
          workspace: parent.workspace,
          webSearcher: setup.webFixture.search,
          webpageFetcher: setup.webFixture.fetch,
          llm: childLlmFactory(),
        );
      } finally {
        onChildEnd?.call();
      }
    },
  );
  final registry = ToolRuntimeRegistry(handlers: [
    ReadToolHandler(),
    WebSearchToolHandler(webSearcher: setup.webFixture.search),
    FetchWebpageToolHandler(webpageFetcher: setup.webFixture.fetch),
    delegate,
  ]);
  final workspaceService = WorkspaceBindingService();
  final chatService = ChatService(llm: parentLlm);
  final harness = TurnHarness(
    plannerService: AgentPlannerService(
      llm: parentLlm,
      availableTools: registry.getAllDefinitions(),
      toolPolicyService: policy,
    ),
    turnRepository: turns,
    turnStepRepository: steps,
    eventRepository: events,
    transcriptBuilderService: TranscriptBuilderService(eventRepository: events),
    turnVerifier: TurnVerifier(),
    toolCallService: ToolCallService(
      toolExecutor: ToolExecutor(
        chatStorage: storage,
        webSearcher: setup.webFixture.search,
        webpageFetcher: setup.webFixture.fetch,
      ),
      runtimeRegistry: registry,
      toolPolicyService: policy,
      hostAdapters: ToolHostAdapters(
        fileTools: setup.fileTools,
        workspace: WorkspaceToolHostAdapters(
          resolveWorkspaceForGroup: (id) async =>
              workspaceService.resolveWorkspaceId(
            (await storage.getGroupById(id))?.workspaceId,
          ),
          ensureWorkspaceForLongLivedOutput: (id) async =>
              WorkspaceTransitionResult(
            workspace: workspaceService.resolveWorkspaceId(
              (await storage.getGroupById(id))?.workspaceId,
            ),
            workspaceChanged: false,
          ),
        ),
      ),
    ),
    chatStorage: storage,
    sessionContextService: SessionContextService(
      chatTurnRepository: turns,
      chatEventRepository: events,
      snapshotRepository: SessionContextSnapshotRepository(storage),
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(
        modelBudgetRegistry: _evalBudgetRegistry(),
      ),
      summaryService: SessionSummaryService(chatService: chatService),
      chatService: chatService,
      settingsRepository: setup.settings,
      runtimeUserContextService: RuntimeUserContextService(
        nowProvider: () => DateTime.utc(2027, 1, 1),
        platformContextProvider: () => const ['Android'],
        workspaceIdResolver: (_) async => 'eval',
      ),
    ),
  );
  final turn = ChatTurn(
    groupId: groupId,
    status: ChatTurnStatus.running,
    modelName: _primaryModel.model,
    providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
    userInput: prompt,
  );
  final turnId = await turns.createTurn(turn);
  final run = manager.start(
    groupId: groupId,
    execute: (attempt) async {
      attempt.bindTurn(turnId);
      await harness
          .runTurn(
            turn: turn.copyWith(id: turnId),
            config: ChatConfig(
              systemPrompt: '',
              promptLocale: PromptLocale.english,
              runtimeConfigOverride: _primaryModel,
              sideRuntimeConfigOverride: _sideModel,
              run: attempt,
            ),
          )
          .drain<void>();
      return AgentRunOutcome.completed;
    },
  )!;
  await run.done;
  return (
    turn: (await turns.getTurn(turnId))!,
    events: await events.listEventsByTurn(turnId),
  );
}

ConfigurableHttpLLM _httpLlm(
  AppSettingsRepository settings,
  MockClient client,
) =>
    ConfigurableHttpLLM(
      settingsRepository: settings,
      httpClient: client,
      mainFlowNetworkRetryAttempts: 1,
      modelBudgetRegistry: _evalBudgetRegistry(),
      modelCapabilityResolver: ModelCapabilityResolver(
        settingsRepository: settings,
        budgetRegistry: _evalBudgetRegistry(),
      ),
    );

ModelBudgetRegistry _evalBudgetRegistry() => ModelBudgetRegistry(
      runtimeOverrides: {
        _primaryModel.model: ModelBudgetRegistry()
            .resolvePolicy(_primaryModel.model)
            .copyWith(maxContextTokens: 128000),
      },
    );

List<Map<String, dynamic>> _extractSubagents(List<ChatEvent> events) {
  final out = <Map<String, dynamic>>[];
  for (final event in events) {
    if (event.eventType != ChatEventType.toolResult) continue;
    final payload = event.payloadJson;
    if (payload?['toolName'] != DelegateReadonlyToolHandler.name) continue;
    final subagents = (payload?['data'] as Map?)?['subagents'];
    if (subagents is List) {
      out.addAll(subagents.whereType<Map>().map(Map<String, dynamic>.from));
    }
  }
  return out;
}
