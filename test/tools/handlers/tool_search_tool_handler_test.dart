@Tags(['unit'])
library;

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/skill_invocation_guard.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_search_result_formatter.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

void main() {
  group('ToolSearchToolHandler', () {
    Future<AppSettingsRepository> createSettings() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      return AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    }

    test('browses deferred tools on empty query and matches keywords/locale',
        () async {
      final settings = await createSettings();
      final policy = ToolPolicyService(repository: settings);
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );
      final handler = registry.findHandler(ToolSearchToolHandler.toolName)!;
      expect(handler.definition.isConcurrencySafe, isTrue);
      expect(handler.definition.canReadAlongsideQuestion, isTrue);

      final browseArgs = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(browseArgs.isValid, isTrue);
      expect(browseArgs.normalizedArguments, {'query': '', 'limit': 8});

      final browseResult = await handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: ToolSearchToolHandler.toolName,
        arguments: browseArgs.normalizedArguments,
        history: const <ChatMessage>[],
        now: DateTime(2026),
      ));
      expect(browseResult.status, ToolExecutionStatus.success);
      final browsedTools =
          (browseResult.data['tools'] as List).cast<Map<String, dynamic>>();
      final browsedNames = browsedTools.map((e) => e['name']).toList();
      expect(
        browsedNames,
        containsAll([
          'list_calendar_events',
          'create_calendar_event',
          'create_reminder',
          'share_result',
        ]),
      );
      // Eager tools and meta tools must not appear in deferred browse results.
      expect(browsedNames, isNot(contains('web_search')));
      expect(browsedNames, isNot(contains('tool_search')));
      expect(browsedNames, isNot(contains('call_tool')));
      expect(browsedNames, isNot(contains('ask_user_question')));

      final calendarEntry = browsedTools
          .singleWhere((item) => item['name'] == 'create_calendar_event');
      expect(calendarEntry['category'], 'calendar');
      expect(calendarEntry['requiresConfirmation'], isTrue);
      expect(calendarEntry['requiresExplicitApproval'], isFalse);
      expect(calendarEntry['inputSchema'], isA<Map<String, dynamic>>());
      expect(
        browseResult.data['content'],
        allOf(
          contains('create_calendar_event'),
          contains('call_tool'),
        ),
      );

      // Chinese keyword query matches reminder tool.
      final queryResult = await handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: ToolSearchToolHandler.toolName,
        arguments: const {'query': '闹钟 提醒', 'limit': 5},
        history: const <ChatMessage>[],
        now: DateTime(2026),
      ));
      final matchedTools =
          (queryResult.data['tools'] as List).cast<Map<String, dynamic>>();
      expect(matchedTools.first['name'], 'create_reminder');
      expect(queryResult.data['totalMatched'], greaterThanOrEqualTo(1));
    });

    test('clamps limit to 1..20 and rejects non-string query or bad limit',
        () async {
      final settings = await createSettings();
      final policy = ToolPolicyService(repository: settings);
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );
      final handler = registry.findHandler(ToolSearchToolHandler.toolName)!;

      final clampedHigh = await handler.normalizeArguments(
        rawArguments: const {'query': 'calendar', 'limit': 99},
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(clampedHigh.isValid, isTrue);
      expect(clampedHigh.normalizedArguments['limit'], 20);

      final clampedLow = await handler.normalizeArguments(
        rawArguments: const {'query': 'calendar', 'limit': 0},
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(clampedLow.isValid, isTrue);
      expect(clampedLow.normalizedArguments['limit'], 1);

      final badQuery = await handler.normalizeArguments(
        rawArguments: const {'query': 123},
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(badQuery.isValid, isFalse);
      expect(badQuery.errorCode, 'invalid_query');

      final badLimit = await handler.normalizeArguments(
        rawArguments: const {'limit': 'five'},
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026),
      );
      expect(badLimit.isValid, isFalse);
      expect(badLimit.errorCode, 'invalid_limit');
    });

    test(
        'never leaks blocked, revoked MCP, unactivated-skill-gated, or unsupported-platform tools',
        () async {
      final settings = await createSettings();
      await settings.addBlockedToolName('share_result');

      var mcpActive = true;
      final policy = ToolPolicyService(
        repository: settings,
        isDynamicToolAvailable: (name) async =>
            name == 'mcp__srv__lookup_ticket' && mcpActive,
      );

      late final ToolRuntimeRegistry registry;
      final searchHandler = ToolSearchToolHandler(
        registryProvider: () => registry,
        toolPolicyServiceProvider: () => policy,
        platformProvider: () => 'web',
      );
      registry = ToolRuntimeRegistry(
        handlers: [
          searchHandler,
          _FakeDeferredHandler(
            const ToolDefinition(
              name: 'share_result',
              title: 'Share Result',
              deferLoading: true,
              deferredCategory: 'system',
              supportedPlatforms: ['android', 'ios', 'web'],
            ),
          ),
          _FakeDeferredHandler(
            const ToolDefinition(
              name: 'android_only_deferred',
              title: 'Android Only Tool',
              deferLoading: true,
              deferredCategory: 'system',
              supportedPlatforms: ['android'],
            ),
          ),
          _FakeDeferredHandler(
            const ToolDefinition(
              name: 'skill_gated_deferred',
              title: 'Skill Gated Tool',
              deferLoading: true,
              deferredCategory: 'special',
              requiredPreinstalledSkillId: 'demo-skill',
              supportedPlatforms: ['android', 'ios', 'web'],
            ),
          ),
          _FakeDeferredHandler(
            const ToolDefinition(
              name: 'mcp__srv__lookup_ticket',
              title: 'Tracker · Lookup Ticket',
              descriptionForModel: 'Reads one ticket.',
              supportedPlatforms: ['android', 'ios', 'web'],
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'key': ToolArgumentProperty.string(description: 'Ticket key'),
                },
                required: ['key'],
              ),
            ),
          ),
        ],
      );

      // Initially: MCP tool is active, share_result is blocked, android_only is
      // unsupported on web, and skill_gated_deferred lacks skill activation.
      final first = await searchHandler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: ToolSearchToolHandler.toolName,
        arguments: const {'query': '', 'limit': 10},
        history: const <ChatMessage>[],
        currentTurnEvents: const <ChatEvent>[],
        now: DateTime(2026),
      ));
      expect(
        (first.data['tools'] as List).map((e) => (e as Map)['name']).toList(),
        ['mcp__srv__lookup_ticket'],
      );

      // Revoking MCP hides it; activating the preinstalled skill exposes the
      // skill-gated tool.
      mcpActive = false;
      final skillEvent = ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.userMessage,
        role: MessageRole.user,
        content: 'Skill activated',
        payloadJson: {
          'userMessageKind': ChatEventUserMessageKind.systemReminder.name,
          InvokedSkillContext.explicitEventKey:
              SkillInvocationGuard.reminderPayload(
            InvokedSkillContext(
              skillId: 'demo-skill',
              name: 'Demo Skill',
              qualifiedPath: preinstalledSkillPath('demo-skill'),
              baseDirectory: preinstalledSkillPath('demo-skill'),
              instructionBody: 'Use skill_gated_deferred.',
            ),
            SkillInvocationSource.user,
          ),
        },
      );
      final second = await searchHandler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: ToolSearchToolHandler.toolName,
        arguments: const {'query': '', 'limit': 10},
        history: const <ChatMessage>[],
        currentTurnEvents: [skillEvent],
        now: DateTime(2026),
      ));
      expect(
        (second.data['tools'] as List).map((e) => (e as Map)['name']).toList(),
        ['skill_gated_deferred'],
      );
    });

    test('fails closed when ToolPolicyService is unavailable', () async {
      late final ToolRuntimeRegistry registry;
      final searchHandler = ToolSearchToolHandler(
        registryProvider: () => registry,
        toolPolicyServiceProvider: () => null,
        platformProvider: () => 'android',
      );
      registry = ToolRuntimeRegistry(
        handlers: [
          searchHandler,
          _FakeDeferredHandler(
            const ToolDefinition(
              name: 'create_reminder',
              deferLoading: true,
              deferredCategory: 'calendar',
            ),
          ),
        ],
      );

      final result = await searchHandler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: ToolSearchToolHandler.toolName,
        arguments: const {'query': '', 'limit': 8},
        history: const <ChatMessage>[],
        now: DateTime(2026),
      ));
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'tool_policy_unavailable');
    });

    test('ToolSearchResultFormatter projects structured results cleanly', () {
      const result = ToolResult(
        toolName: ToolSearchToolHandler.toolName,
        status: ToolExecutionStatus.success,
        data: {
          'query': 'ticket',
          'totalMatched': 2,
          'tools': [
            {
              'name': 'mcp__srv__delete_ticket',
              'title': 'Tracker · Delete Ticket',
              'description': 'Deletes a ticket permanently.',
              'category': 'mcp',
              'requiresConfirmation': true,
              'requiresExplicitApproval': true,
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'key': {'type': 'string'},
                },
                'required': ['key'],
              },
            },
          ],
        },
      );

      final projected = ToolSearchResultFormatter.projectResult(result);
      expect(projected, isNotNull);
      expect(projected, contains('mcp__srv__delete_ticket'));
      expect(projected, contains('explicit_approval_required'));
      expect(projected, contains('call_tool'));
      expect(projected, contains('Showing 1 of 2 matches'));
    });
  });
}

class _FakeDeferredHandler extends ToolHandler {
  _FakeDeferredHandler(this._definition);

  final ToolDefinition _definition;

  @override
  ToolDefinition get definition => _definition;

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async => ToolResult(
        toolName: _definition.name,
        status: ToolExecutionStatus.success,
      );
}
