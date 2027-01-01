@Tags(['unit'])
library;

import 'dart:io';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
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

import '../testing/agent_eval/web_fixture_replay.dart';
import '../testing/testing.dart';

const _workspace = ResolvedWorkspace(
  workspaceId: 'explore',
  isDefault: false,
  fileRoot: '/workspaces/explore',
);
const _primaryModel = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://example.org/v1',
  model: 'primary-model',
);
const _sideModel = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://example.org/v1',
  model: 'side-fast-model',
);

void main() {
  late FileToolRootService root;
  late AppSettingsRepository settings;
  late AgentRunManager manager;
  late FileToolHostAdapters files;

  Future<File> writeFile(String agentPath, String content) async {
    final file = root.resolveFile(agentPath.substring(1));
    await file.parent.create(recursive: true);
    return file.writeAsString(content);
  }

  setUp(() async {
    final folder = await Directory.systemTemp.createTemp('subagent-profiles-');
    addTearDown(() => folder.delete(recursive: true));
    root = FileToolRootService(rootDirectory: folder);
    final policy = FileToolPathPolicy(rootService: root);
    files = FileToolHostAdapters(
      rootService: root,
      pathPolicy: policy,
      sessionGuard: FileToolSessionGuard(),
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService: FileToolDiscoveryService(
        rootService: root,
        pathPolicy: policy,
      ),
    );
    manager = AgentRunManager(maxConcurrentRuns: 2);
    SharedPreferences.setMockInitialValues({});
    settings = AppSettingsRepository(await SharedPreferences.getInstance());
  });

  test('webResearch profile records verified fetched pages and uses side model',
      () async {
    const pageUrl = 'https://docs.example.com/guide';
    const snippetOnlyUrl = 'https://docs.example.com/unfetched';
    final webFixture = WebFixtureReplay(
      searchByQuery: const {
        'guide': [
          WebSearchFixtureHit(
            title: 'Official Guide',
            url: pageUrl,
            snippet: 'Guide summary.',
          ),
          WebSearchFixtureHit(
            title: 'Unfetched Page',
            url: snippetOnlyUrl,
            snippet: 'Never fetched.',
          ),
        ],
      },
      pagesByUrl: const {
        pageUrl: WebpageFixtureSnapshot(
          url: pageUrl,
          title: 'Official Guide',
          content: 'Max batch size is 3 tasks.',
        ),
      },
    );

    final planner = _scriptedPlanner((round, tools, context) async {
      expect(tools, unorderedEquals(['web_search', 'fetch_webpage']));
      switch (round) {
        case 1:
          return _toolCall('web_search', {'query': 'guide'}, 'ws-1');
        case 2:
          expect(context, contains(pageUrl));
          return _toolCall('fetch_webpage', {'url': pageUrl}, 'fw-1');
        default:
          expect(context, contains('Max batch size is 3 tasks.'));
          return _finalAnswer('Max batch size is 3 tasks.');
      }
    });

    late ReadOnlySubagentResult result;
    final run = manager.startDetached(execute: (child) async {
      result = await runReadOnlySubagent(
        task: ReadOnlySubagentTask(
          profile: ReadOnlySubagentProfile.webResearch,
          goal: 'Check the documented max batch size.',
          context: '',
        ),
        child: child,
        manager: manager,
        model: _primaryModel,
        sideModel: _sideModel,
        modelMode: ReadOnlySubagentModelMode.preferSide,
        promptLocale: PromptLocale.english,
        settingsRepository: settings,
        webSearcher: webFixture.search,
        webpageFetcher: webFixture.fetch,
        llm: planner,
      );
      return AgentRunOutcome.completed;
    });
    await run.done;

    expect(result.status, 'completed');
    expect(result.profile, ReadOnlySubagentProfile.webResearch);
    expect(result.modelUsed, _sideModel.model);
    expect(result.usedSideModel, isTrue);
    expect(result.toolCalls, 2);
    expect(result.webSources, hasLength(1));
    expect(result.webSources.single.effectiveUrl, pageUrl);
    expect(result.webSources.single.title, 'Official Guide');
    expect(planner.lastPlanCall?.config.runtimeConfigOverride, same(_sideModel));
  });

  test('preferSide falls back to parent model when sideModelUnavailable is true',
      () async {
    final planner = _scriptedPlanner((_, __, ___) async {
      return _finalAnswer('Completed with parent model.');
    });
    late ReadOnlySubagentResult result;
    final run = manager.startDetached(execute: (child) async {
      result = await runReadOnlySubagent(
        task: ReadOnlySubagentTask(
          profile: ReadOnlySubagentProfile.webResearch,
          goal: 'Summarize supplied context.',
          context: 'Fact A = 42.',
        ),
        child: child,
        manager: manager,
        model: _primaryModel,
        sideModel: _sideModel,
        sideModelUnavailable: true,
        modelMode: ReadOnlySubagentModelMode.preferSide,
        promptLocale: PromptLocale.english,
        settingsRepository: settings,
        webSearcher: WebFixtureReplay().search,
        webpageFetcher: WebFixtureReplay().fetch,
        llm: planner,
      );
      return AgentRunOutcome.completed;
    });
    await run.done;

    expect(result.status, 'completed');
    expect(result.modelUsed, _primaryModel.model);
    expect(result.usedSideModel, isFalse);
    expect(
      planner.lastPlanCall?.config.runtimeConfigOverride,
      same(_primaryModel),
    );
  });

  test('webResearch honors live ToolPolicyService blocks on web tools',
      () async {
    await settings.addBlockedToolName('web_search');
    final webFixture = WebFixtureReplay();
    final planner = _scriptedPlanner((round, tools, _) async {
      expect(tools, ['fetch_webpage']);
      return _finalAnswer('Web search is blocked.');
    });

    late ReadOnlySubagentResult result;
    final run = manager.startDetached(execute: (child) async {
      result = await runReadOnlySubagent(
        task: ReadOnlySubagentTask(
          profile: ReadOnlySubagentProfile.webResearch,
          goal: 'Check status.',
          context: '',
        ),
        child: child,
        manager: manager,
        model: _primaryModel,
        promptLocale: PromptLocale.english,
        settingsRepository: settings,
        webSearcher: webFixture.search,
        webpageFetcher: webFixture.fetch,
        llm: planner,
      );
      return AgentRunOutcome.completed;
    });
    await run.done;

    expect(result.status, 'completed');
    expect(webFixture.searchCalls, 0);
  });

  test('workspaceExplore discovers nested files and blocks outside-workspace paths',
      () async {
    await writeFile('/workspaces/explore/docs/budget.md', 'Q4 cap is 120k.');
    await writeFile('/workspaces/other/secret.md', 'Top secret.');

    final planner = _scriptedPlanner((round, tools, context) async {
      expect(tools, unorderedEquals(['LS', 'Glob', 'Grep', 'Read']));
      expect(context, isNot(contains('Top secret.')));
      switch (round) {
        case 1:
          return _toolCall(
            'Read',
            {'file_path': '/workspaces/other/secret.md'},
            'bad-read',
          );
        case 2:
          expect(context, contains('subagent_read_outside_scope'));
          return _toolCall('Glob', {'pattern': '**/*.md'}, 'glob-1');
        case 3:
          expect(context, contains('/workspaces/explore/docs/budget.md'));
          return _toolCall(
            'Read',
            {'file_path': '/workspaces/explore/docs/budget.md'},
            'read-1',
          );
        default:
          expect(context, contains('Q4 cap is 120k.'));
          return _finalAnswer('Q4 cap is 120k.');
      }
    });

    late ReadOnlySubagentResult result;
    final run = manager.startDetached(execute: (child) async {
      result = await runReadOnlySubagent(
        task: ReadOnlySubagentTask(
          profile: ReadOnlySubagentProfile.workspaceExplore,
          goal: 'Find Q4 cap in workspace docs.',
          context: '',
        ),
        child: child,
        manager: manager,
        model: _primaryModel,
        promptLocale: PromptLocale.english,
        settingsRepository: settings,
        fileTools: files,
        workspace: _workspace,
        llm: planner,
      );
      return AgentRunOutcome.completed;
    });
    await run.done;

    expect(result.status, 'completed');
    expect(result.profile, ReadOnlySubagentProfile.workspaceExplore);
    expect(result.sources, ['/workspaces/explore/docs/budget.md']);
    expect(result.answer, contains('120k'));
  });
}

FakeBaseLLM _scriptedPlanner(
  Future<ModelTurnDecision> Function(
    int round,
    List<String> tools,
    String context,
  ) respond,
) {
  var round = 0;
  return FakeBaseLLM(
    onPlanTurnDecision: (call) => respond(
      ++round,
      call.availableTools.map((tool) => tool.name).toList(),
      call.carriers
          .whereType<SyntheticCarrier>()
          .map((carrier) => carrier.content)
          .join('\n'),
    ),
  );
}

ModelTurnDecision _toolCall(
  String toolName,
  Map<String, dynamic> arguments,
  String callId,
) =>
    ModelTurnDecision(
      toolCalls: [
        ModelToolCall(
          providerCallId: callId,
          toolName: toolName,
          arguments: arguments,
          sequence: 0,
        ),
      ],
      assistantMessage: null,
      providerState: const {},
      isTerminal: false,
    );

ModelTurnDecision _finalAnswer(String answer) => ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: answer,
      providerState: const {},
      isTerminal: true,
    );
