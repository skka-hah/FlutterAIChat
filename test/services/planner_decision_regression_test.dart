import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/handlers/ask_user_question_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Planner decision regression', () {
    // Control the model output separately from the user's phrasing. No tool
    // is executed here. The planner should not infer a route from the text.
    Future<ModelTurnDecision> plan(
      String input,
      ModelTurnDecision decision, {
      Set<String> unavailable = const {},
    }) async {
      final llm = _CapturingStructuredPlannerLLM(decision: decision);
      final tools = [
        ..._allTools,
        AskUserQuestionToolHandler().definition,
      ].where((tool) => !unavailable.contains(tool.name)).toList();
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: tools,
      );
      final result = await service.planNextDecision(
        turn: _turn(input),
        transcript: [_userEvent(input)],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: [SyntheticCarrier.user(input)],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );
      expect(
          llm.lastToolNames, unorderedEquals(tools.map((tool) => tool.name)));
      return result!;
    }

    const input = '帮我查一下周末开放情况，做个安排。';
    for (final request in [
      input,
      '请总结这个网页 https://example.com',
      '帮我查一下 OpenAI 最近的发布',
      '明天下午三点提醒我开会',
      '简单解释一下 Riverpod',
    ]) {
      test('保留可用工具和模型返回的正文 · $request', () async {
        const response = '还需要确认一个细节。\n\n  请保留这行的缩进。';
        final result = await plan(
          request,
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: response,
            providerState: {},
            isTerminal: true,
          ),
        );
        expect(result.assistantMessage, response);
        expect(result.toolCalls, isEmpty);
        expect(result.skippedToolCalls, isEmpty);
        expect(result.isTerminal, isTrue);
      });
    }

    const search = ModelToolCall(
      providerCallId: 'research',
      toolName: 'web_search',
      arguments: {'query': 'weekend opening times'},
      sequence: 1,
    );
    ModelTurnDecision call(ModelToolCall operation) => ModelTurnDecision(
          toolCalls: [operation],
          assistantMessage: null,
          providerState: const {},
          isTerminal: false,
        );

    test('同一请求可以先查询，也可以澄清一个或多个条件', () async {
      const place = {'id': 'place', 'question': '想去哪里？'};
      const date = {'id': 'date', 'question': '周六还是周日？'};
      for (final operation in [
        search,
        for (final questions in const [
          [place],
          [date, place]
        ])
          ModelToolCall(
            providerCallId: 'clarify',
            toolName: 'ask_user_question',
            arguments: {'questions': questions},
            sequence: 1,
          ),
      ]) {
        final result = await plan(input, call(operation));
        expect(result.isTerminal, isFalse);
        expect(result.skippedToolCalls, isEmpty);
        final next = result.toolCalls.single;
        expect(next.providerCallId, operation.providerCallId);
        expect(next.toolName, operation.toolName);
        expect(next.arguments, operation.arguments);
      }
    });

    test('相同请求缺少检索能力时保留未执行的调用身份', () async {
      final result =
          await plan(input, call(search), unavailable: {search.toolName});
      expect(result.toolCalls, isEmpty);
      final skipped = result.skippedToolCalls.single;
      expect(skipped.call.providerCallId, search.providerCallId);
      expect(skipped.reason, 'unsupported_tool');
    });
  });
}

const _allTools = [
  ToolDefinition(
    name: 'web_search',
    title: '联网搜索',
    descriptionForModel: '当用户需要实时外部资料时使用。',
    argumentSchema: ToolArgumentSchema(
      properties: {
        'query': ToolArgumentProperty.string(description: '搜索词'),
      },
      required: ['query'],
    ),
  ),
  ToolDefinition(
    name: 'fetch_webpage',
    title: '读取网页',
    descriptionForModel: '当用户已经提供 URL 时使用。',
    argumentSchema: ToolArgumentSchema(
      properties: {
        'url': ToolArgumentProperty.string(description: '网页链接'),
      },
      required: ['url'],
    ),
  ),
  ToolDefinition(
    name: 'create_reminder',
    title: '创建提醒',
    descriptionForModel: '当用户明确要求提醒时使用。',
    argumentSchema: ToolArgumentSchema(
      properties: {
        'title': ToolArgumentProperty.string(description: '标题'),
        'dueAt': ToolArgumentProperty.string(description: '时间'),
      },
      required: ['title', 'dueAt'],
    ),
  ),
  ToolDefinition(
    name: 'share_result',
    title: '分享结果',
    descriptionForModel: '当用户明确要求分享时使用。',
    argumentSchema: ToolArgumentSchema(
      properties: {
        'text': ToolArgumentProperty.string(description: '正文'),
      },
      required: ['text'],
    ),
  ),
];

ChatTurn _turn(String input) => ChatTurn(
      id: 1,
      groupId: 1,
      status: ChatTurnStatus.running,
      userInput: input,
    );

ChatEvent _userEvent(String input) => ChatEvent(
      turnId: 1,
      groupId: 1,
      sequence: 1,
      eventType: ChatEventType.userMessage,
      role: MessageRole.user,
      content: input,
    );

Future<ToolPolicyService> _createToolPolicyService() async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return ToolPolicyService(
    repository: AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    ),
  );
}

class _CapturingStructuredPlannerLLM implements BaseLLM {
  final ModelTurnDecision decision;
  List<String> lastToolNames = const [];

  _CapturingStructuredPlannerLLM({required this.decision});

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'regression-planner';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    lastToolNames =
        availableTools.map((tool) => tool.name).toList(growable: false);
    return decision;
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';
}
