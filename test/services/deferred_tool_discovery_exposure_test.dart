@Tags(['unit'])
library;

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/planner_tool_exposure_service.dart';
import 'package:ai_chat/services/prompt/deferred_tool_summary_builder.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

void main() {
  Future<AppSettingsRepository> createSettings() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    return AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
  }

  group('Deferred tool exposure and runtime summary', () {
    test(
        'PlannerToolExposureService filters deferred & mcp__ tools only when tool_search is visible',
        () {
      final service = PlannerToolExposureService();
      final tools = [
        ToolAccessSnapshot.autoRun(
          definition: const ToolDefinition(name: 'web_search'),
        ),
        ToolAccessSnapshot.autoRun(
          definition: const ToolDefinition(
            name: 'list_calendar_events',
            deferLoading: true,
            deferredCategory: 'calendar',
          ),
        ),
        ToolAccessSnapshot.autoRun(
          definition: const ToolDefinition(
            name: 'mcp__srv__lookup_ticket',
          ),
        ),
      ];

      // Without tool_search: preserve 100% existing eager exposure.
      final withoutSearch = service.selectEagerPlannerToolAccess(
        visibleTools: tools,
      );
      expect(
        withoutSearch.map((t) => t.definition.name).toList(),
        ['web_search', 'list_calendar_events', 'mcp__srv__lookup_ticket'],
      );

      // With tool_search: omit deferLoading and mcp__* tools from eager wire list.
      final withSearch = service.selectEagerPlannerToolAccess(
        visibleTools: [
          ToolAccessSnapshot.autoRun(
            definition: const ToolDefinition(name: ToolSearchToolHandler.toolName),
          ),
          ToolAccessSnapshot.autoRun(
            definition: const ToolDefinition(name: CallToolHandler.toolName),
          ),
          ...tools,
        ],
      );
      expect(
        withSearch.map((t) => t.definition.name).toList(),
        ['tool_search', 'call_tool', 'web_search'],
      );
    });

    test(
        'AgentPlannerService keeps wire tools[] eager and cache-stable while allowing direct and call_tool invocations of authorized deferred tools',
        () async {
      final settings = await createSettings();
      final policy = ToolPolicyService(
        repository: settings,
        isDynamicToolAvailable: (name) async => name == 'mcp__srv__lookup',
      );

      const availableTools = [
        ToolDefinition(name: ToolSearchToolHandler.toolName),
        ToolDefinition(name: CallToolHandler.toolName),
        ToolDefinition(name: 'web_search'),
        ToolDefinition(
          name: 'list_calendar_events',
          deferLoading: true,
          deferredCategory: 'calendar',
        ),
        ToolDefinition(
          name: 'mcp__srv__lookup',
          title: 'Tracker · Lookup',
        ),
        ToolDefinition(
          name: 'mcp__srv__revoked',
          title: 'Tracker · Revoked',
        ),
      ];

      var callIndex = 0;
      final seenWireToolLists = <List<String>>[];
      final llm = FakeBaseLLM(
        onPlanTurnDecision: (call) async {
          seenWireToolLists.add(
            call.availableTools.map((tool) => tool.name).toList(),
          );
          if (callIndex == 0) {
            callIndex++;
            // Direct call to authorized deferred tool after searching succeeds.
            return const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'call_direct_1',
                  toolName: 'mcp__srv__lookup',
                  sequence: 0,
                  arguments: {'id': '1'},
                ),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            );
          }
          callIndex++;
          // Direct call to revoked MCP tool is rejected as unsupported_tool.
          return const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                providerCallId: 'call_revoked_1',
                toolName: 'mcp__srv__revoked',
                sequence: 0,
                arguments: {'id': '2'},
              ),
            ],
            assistantMessage: null,
            providerState: {},
            isTerminal: false,
          );
        },
      );

      final planner = AgentPlannerService(
        llm: llm,
        toolPolicyService: policy,
        availableTools: availableTools,
      );
      final turn = ChatTurn(
        id: 1,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: 'check issue',
      );
      final transcript = [
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'check issue',
        ),
      ];

      final directDecision = await planner.planNextDecision(
        turn: turn,
        transcript: transcript,
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: true,
      );
      expect(directDecision?.toolCalls.map((c) => c.toolName).toList(), [
        'mcp__srv__lookup',
      ]);

      final revokedDecision = await planner.planNextDecision(
        turn: turn,
        transcript: transcript,
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: true,
      );
      expect(revokedDecision?.toolCalls, isEmpty);
      expect(revokedDecision?.diagnosticCode, 'planner_unsupported_tool');

      // Wire tools[] stayed identical and deferred-free across both rounds.
      expect(seenWireToolLists, [
        ['tool_search', 'call_tool', 'web_search'],
        ['tool_search', 'call_tool', 'web_search'],
      ]);
    });

    test(
        'DeferredToolSummaryBuilder emits compact schema-free index only when authorized deferred tools exist',
        () async {
      final settings = await createSettings();
      await settings.addBlockedToolName('share_result');
      final policy = ToolPolicyService(
        repository: settings,
        isDynamicToolAvailable: (name) async =>
            name.startsWith('mcp__tracker__'),
      );
      const builder = DeferredToolSummaryBuilder();

      // Absent tool_search -> returns null.
      expect(
        await builder.buildSummary(
          definitions: const [
            ToolDefinition(
              name: 'list_calendar_events',
              deferLoading: true,
              deferredCategory: 'calendar',
            ),
          ],
          toolPolicyService: policy,
        ),
        isNull,
      );

      // With tool_search and mixed authorized/blocked/revoked deferred tools.
      final summary = await builder.buildSummary(
        definitions: const [
          ToolDefinition(name: ToolSearchToolHandler.toolName),
          ToolDefinition(name: CallToolHandler.toolName),
          ToolDefinition(
            name: 'list_calendar_events',
            title: 'Read Calendar Events',
            deferLoading: true,
            deferredCategory: 'calendar',
          ),
          ToolDefinition(
            name: 'create_reminder',
            title: 'Create Reminder',
            deferLoading: true,
            deferredCategory: 'calendar',
          ),
          ToolDefinition(
            name: 'share_result',
            title: 'Share Result',
            deferLoading: true,
            deferredCategory: 'system',
          ),
          ToolDefinition(
            name: 'mcp__tracker__lookup',
            title: 'Issue Tracker · Lookup',
          ),
          ToolDefinition(
            name: 'mcp__tracker__update',
            title: 'Issue Tracker · Update',
          ),
          ToolDefinition(
            name: 'mcp__revoked__secret',
            title: 'Revoked Server · Secret',
          ),
        ],
        toolPolicyService: policy,
      );

      expect(summary, isNotNull);
      expect(summary, startsWith('# deferredTools\n'));
      expect(summary, contains('calendar: 2 tools'));
      expect(summary, contains('mcp (Issue Tracker): 2 tools'));
      expect(summary, isNot(contains('Share Result')));
      expect(summary, isNot(contains('Revoked Server')));
      expect(summary, isNot(contains('"properties"')));
      expect(summary!.length, lessThanOrEqualTo(480));

      // Integrates cleanly with RuntimeUserContextService.
      final contextService = RuntimeUserContextService(
        nowProvider: () => DateTime(2026, 5, 1, 9, 0),
        platformContextProvider: () => const ['Current runtime platform: Android app.'],
      ).withDeferredToolSummaryProvider((_) async => summary);

      final snapshot = await contextService.buildSnapshot(groupId: 1);
      expect(
        snapshot.additionalSections.any((s) => s.startsWith('# deferredTools')),
        isTrue,
      );

      // Default RuntimeUserContextService without provider emits no deferredTools section.
      final defaultSnapshot = await RuntimeUserContextService(
        nowProvider: () => DateTime(2026, 5, 1, 9, 0),
        platformContextProvider: () => const [],
      ).buildSnapshot(groupId: 1);
      expect(
        defaultSnapshot.additionalSections
            .any((s) => s.startsWith('# deferredTools')),
        isFalse,
      );
    });

    test(
        'buildDefaultToolRuntimeRegistry gates tool_search and call_tool behind enableDeferredToolDiscovery',
        () async {
      final settings = await createSettings();
      final policy = ToolPolicyService(repository: settings);
      final executor = ToolExecutor(chatStorage: FakeChatStorage());

      final defaultRegistry =
          buildDefaultToolRuntimeRegistry(toolExecutor: executor);
      expect(defaultRegistry.findHandler('tool_search'), isNull);
      expect(defaultRegistry.findHandler('call_tool'), isNull);

      final deferredRegistry = buildDefaultToolRuntimeRegistry(
        toolExecutor: executor,
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );
      expect(deferredRegistry.findHandler('tool_search'), isNotNull);
      expect(deferredRegistry.findHandler('call_tool'), isNotNull);
    });
  });
}
