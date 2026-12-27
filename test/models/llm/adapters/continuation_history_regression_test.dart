import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const runtime = LLMConfig(
    apiUrl: 'https://gateway.example/v1',
    apiKey: 'k',
    model: 'offline-model',
  );

  test('Responses SDK pairs interaction output by call id without server state',
      () {
    final request =
        const SdkResponsesAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: const [
        SyntheticCarrier.user('Choose a format'),
        RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.openaiResponses,
          rawJson: {
            'id': 'resp_server',
            'output': [
              {
                'type': 'function_call',
                'id': 'fc_item',
                'call_id': 'call_question',
                'name': 'ask_user_question',
                'arguments': '{"questions":[]}',
              },
            ],
          },
        ),
        SyntheticCarrier.toolResult(
            toolCallId: 'call_question', content: 'PDF'),
      ],
      config: ChatConfig(systemPrompt: ''),
      modelName: runtime.model,
      availableTools: const [],
      parallelToolCalls: false,
      runtimeConfig: runtime,
    ) as ResponsesRequestSpec;
    final json = request.request.toJson();
    expect(json['store'], isFalse);
    expect(json.containsKey('previous_response_id'), isFalse);
    final input = json['input'] as List;
    expect(input, hasLength(3));
    expect(input[1]['type'], 'function_call');
    expect(input[1]['call_id'], 'call_question');
    expect(input[2]['type'], 'function_call_output');
    expect(input[2]['call_id'], 'call_question');
    expect(input[2]['output'], 'PDF');
  });

  test('Anthropic SDK keeps signed thinking and groups all adjacent results',
      () {
    final request =
        const SdkAnthropicMessagesAdapter().buildPlannerRequestSpecFromCarriers(
      carriers: const [
        SyntheticCarrier.user('Compare the two sources'),
        RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.anthropicMessages,
          rawJson: {
            'role': 'assistant',
            'content': [
              {'type': 'thinking', 'thinking': 'plan', 'signature': 'sig-a'},
              {
                'type': 'tool_use',
                'id': 'a',
                'name': 'Read',
                'input': {'file_path': 'a'}
              },
              {
                'type': 'tool_use',
                'id': 'b',
                'name': 'Read',
                'input': {'file_path': 'b'}
              },
            ],
          },
        ),
        SyntheticCarrier.toolResult(toolCallId: 'a', content: 'success'),
        SyntheticCarrier.toolResult(toolCallId: 'b', content: 'missing'),
      ],
      config: ChatConfig(systemPrompt: ''),
      modelName: runtime.model,
      availableTools: const [],
      parallelToolCalls: false,
      runtimeConfig: runtime,
      requestOptions: const LlmRequestOptions(maxOutputTokens: 1234),
    ) as AnthropicMessagesRequestSpec;
    final payload = request.request.toJson();
    final messages = payload['messages'] as List;
    expect(messages, hasLength(3));
    expect(messages[1]['role'], 'assistant');
    final assistant = messages[1]['content'] as List;
    expect(assistant[0]['type'], 'thinking');
    expect(assistant[0]['signature'], 'sig-a');
    expect(assistant.skip(1).map((item) => item['id']), ['a', 'b']);
    expect(messages[2]['role'], 'user');
    final results = messages[2]['content'] as List;
    expect(results.map((item) => item['tool_use_id']), ['a', 'b']);
    expect(results.map((item) => item['content'][0]['text']),
        ['success', 'missing']);
  });
}
