import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/llm_cache_request_options.dart';
import 'package:ai_chat/models/llm/llm_cache_strategy.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uses requestOptions maxOutputTokens for anthropic sdk payload', () {
    const adapter = SdkAnthropicMessagesAdapter();
    final payload = adapter.buildChatPayload(
      messages: [ChatMessage(text: 'hi', role: MessageRole.user)],
      config: ChatConfig(systemPrompt: ''),
      modelName: 'claude',
      stream: false,
      requestOptions: const LlmRequestOptions(maxOutputTokens: 12000),
    );

    expect(payload['max_tokens'], 12000);
  });

  test('moves the transcript breakpoint to the last complete tool result', () {
    const adapter = SdkAnthropicMessagesAdapter();
    const stablePrefix = SyntheticCarrier.system('Stable instructions');
    const user = SyntheticCarrier.user('Search both records');
    const assistant = {
      'role': 'assistant',
      'content': [
        {'type': 'thinking', 'thinking': 'Use tools', 'signature': 'signed'},
        {
          'type': 'tool_use',
          'id': 'one',
          'name': 'search',
          'input': <String, dynamic>{},
        },
        {
          'type': 'tool_use',
          'id': 'two',
          'name': 'search',
          'input': <String, dynamic>{},
        },
      ],
    };

    List<Map<String, dynamic>> buildMessages(
        List<PlannerContextCarrier> carriers) {
      final spec = adapter.buildPlannerRequestSpecFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-sonnet-4-6',
        availableTools: const [],
        parallelToolCalls: true,
        runtimeConfig: const LLMConfig(
          apiKey: 'offline',
          apiUrl: 'https://api.anthropic.com/v1/messages',
          model: 'claude-sonnet-4-6',
        ),
        requestOptions: const LlmRequestOptions(
          maxOutputTokens: 256,
          cache: LlmCacheRequestOptions(
            strategy: LlmCacheStrategy.providerHints,
            markStableSystemPrefix: true,
          ),
        ),
      ) as AnthropicMessagesRequestSpec;
      return (spec.request.toJson()['messages'] as List)
          .cast<Map<String, dynamic>>();
    }

    final first = buildMessages(const [
      stablePrefix,
      user,
      SyntheticCarrier.runtimeReminder('Time A'),
    ]);
    final second = buildMessages(const [
      stablePrefix,
      user,
      RawAssistantCarrier(
        apiStyle: ChatTurnProviderStyle.anthropicMessages,
        rawJson: assistant,
      ),
      SyntheticCarrier.toolResult(toolCallId: 'one', content: 'first'),
      SyntheticCarrier.toolResult(toolCallId: 'two', content: 'second'),
      SyntheticCarrier.runtimeReminder('Time B'),
    ]);

    expect((first[0]['content'] as List).single, {
      'type': 'text',
      'text': 'Search both records',
      'cache_control': {'type': 'ephemeral'},
    });
    expect((second[0]['content'] as List).single,
        {'type': 'text', 'text': 'Search both records'});
    expect(second[1], assistant);
    final results = second[2]['content'] as List;
    expect(results.map((block) => block['tool_use_id']), ['one', 'two']);
    expect(results.first, isNot(contains('cache_control')));
    expect(results.last, containsPair('cache_control', {'type': 'ephemeral'}));
    expect((second[3]['content'] as List).single,
        {'type': 'text', 'text': 'Time B'});
  });
}
