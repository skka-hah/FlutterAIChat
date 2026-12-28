import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const config = LLMConfig(
      apiUrl: 'https://example.test/v1', apiKey: 'test', model: 'test');
  const carriers = [SyntheticCarrier.user('Hello')];
  const tools = [
    PlannerToolOption(
        name: 'read', description: 'Read', inputSchema: {'type': 'object'})
  ];

  test('Responses preserves native max effort and parallel restriction', () {
    final spec =
        const SdkResponsesAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'test',
      availableTools: tools,
      parallelToolCalls: false,
      runtimeConfig: config,
      requestOptions: const LlmRequestOptions(
          reasoningEffort: 'max', maxOutputTokens: 8000),
    ) as ResponsesRequestSpec;
    expect(spec.payload['reasoning']['effort'], 'max');
    expect(spec.payload['max_output_tokens'], 8000);
    expect(spec.payload['parallel_tool_calls'], isFalse);
  });

  test('Chat Completions preserves native max effort', () {
    final spec =
        const SdkChatCompletionsAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'test',
      availableTools: tools,
      parallelToolCalls: true,
      runtimeConfig: config,
      requestOptions: const LlmRequestOptions(reasoningEffort: 'max'),
    ) as ChatCompletionsRequestSpec;
    expect(spec.payload['reasoning_effort'], 'max');
  });

  test('Both OpenAI protocols preserve extra-high effort', () {
    const options = LlmRequestOptions(reasoningEffort: 'xhigh');
    final chat =
        const SdkChatCompletionsAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'test',
      availableTools: tools,
      parallelToolCalls: true,
      runtimeConfig: config,
      requestOptions: options,
    ) as ChatCompletionsRequestSpec;
    final responses =
        const SdkResponsesAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'test',
      availableTools: tools,
      parallelToolCalls: true,
      runtimeConfig: config,
      requestOptions: options,
    ) as ResponsesRequestSpec;
    expect(chat.payload['reasoning_effort'], 'xhigh');
    expect(responses.payload['reasoning']['effort'], 'xhigh');
  });

  test('Chat Completions maps a native thinking toggle', () {
    final spec =
        const SdkChatCompletionsAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'deepseek-v4-pro',
      availableTools: tools,
      parallelToolCalls: true,
      runtimeConfig: config,
      requestOptions: const LlmRequestOptions(
        reasoningEffort: 'none',
        chatThinkingToggle: true,
      ),
    ) as ChatCompletionsRequestSpec;
    expect(spec.payload['thinking'], {'type': 'disabled'});
    expect(spec.payload.containsKey('reasoning_effort'), isFalse);
  });

  test('Anthropic maps adaptive thinking and native effort', () {
    final spec =
        const SdkAnthropicMessagesAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: carriers,
      config: ChatConfig(systemPrompt: ''),
      modelName: 'test',
      availableTools: tools,
      parallelToolCalls: false,
      runtimeConfig: config,
      requestOptions: const LlmRequestOptions(
          reasoningEffort: 'high',
          adaptiveThinking: true,
          maxOutputTokens: 8000),
    ) as AnthropicMessagesRequestSpec;
    final payload = spec.request.toJson();
    expect(payload['thinking'], {'type': 'adaptive'});
    expect(payload['output_config'], {'effort': 'high'});
    expect(payload['tool_choice'],
        {'type': 'auto', 'disable_parallel_tool_use': true});
  });
}
