import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

ChatAttachment _base64Image(String id, {String mime = 'image/png', String data = 'AAAA'}) {
  return ChatAttachment.image(
    localId: id,
    fileName: '$id.png',
    mimeType: mime,
    status: ChatAttachmentStatus.ready,
    providerFileRefJson: {
      'data_url': 'data:$mime;base64,$data',
    },
  );
}

ChatAttachment _remoteImage(String id, String url) {
  return ChatAttachment(
    localId: id,
    kind: ChatAttachmentKind.image,
    source: ChatAttachmentSource.remoteUrl,
    fileName: '$id.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
    providerFileRefJson: {'url': url},
  );
}

void main() {
  const runtimeConfig = LLMConfig(
    apiKey: 'test-key',
    apiUrl: 'https://api.example.com/v1',
    model: 'test-model',
  );

  group('SdkAnthropicMessagesAdapter multimodal toolResult', () {
    const adapter = SdkAnthropicMessagesAdapter();

    test('emits image blocks inside tool_result content and builds typed SDK spec',
        () {
      final carriers = [
        const SyntheticCarrier.system('You are helpful.'),
        const SyntheticCarrier.user('Check the chart'),
        const RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.anthropicMessages,
          rawJson: {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_1',
                'name': 'Read',
                'input': {'file_path': '/workspaces/.default/chart.png'},
              },
            ],
          },
        ),
        SyntheticCarrier.toolResult(
          toolCallId: 'toolu_1',
          content: 'Read path: /workspaces/.default/chart.png',
          attachments: [
            _base64Image('img-1', data: 'iVBORw=='),
            _remoteImage('img-2', 'https://example.com/pic.png'),
          ],
        ),
      ];

      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-3-7-sonnet',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
      );

      final messages = payload['messages'] as List;
      final toolResultMessage = messages.last as Map;
      expect(toolResultMessage['role'], 'user');
      final toolResultBlock = (toolResultMessage['content'] as List).single as Map;
      expect(toolResultBlock['type'], 'tool_result');
      expect(toolResultBlock['tool_use_id'], 'toolu_1');
      final blocks = toolResultBlock['content'] as List;
      expect(blocks, hasLength(3));
      expect(blocks[0], {
        'type': 'text',
        'text': 'Read path: /workspaces/.default/chart.png',
      });
      expect(blocks[1], {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': 'image/png',
          'data': 'iVBORw==',
        },
      });
      expect(blocks[2], {
        'type': 'image',
        'source': {
          'type': 'url',
          'url': 'https://example.com/pic.png',
        },
      });

      final spec = adapter.buildPlannerRequestSpecFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-3-7-sonnet',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
        runtimeConfig: runtimeConfig,
        requestOptions: const LlmRequestOptions(maxOutputTokens: 1024),
      );
      expect(spec, isA<AnthropicMessagesRequestSpec>());
    });
  });

  group('SdkResponsesAdapter multimodal toolResult', () {
    const adapter = SdkResponsesAdapter();

    test('keeps string output when attachments empty and emits array output with images',
        () {
      final carriers = [
        const SyntheticCarrier.user('Check both tools'),
        const RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.openaiResponses,
          rawJson: {
            'output': [
              {
                'type': 'function_call',
                'call_id': 'call_text',
                'name': 'Read',
                'arguments': '{"file_path":"a.txt"}',
              },
              {
                'type': 'function_call',
                'call_id': 'call_img',
                'name': 'Read',
                'arguments': '{"file_path":"chart.png"}',
              },
            ],
          },
        ),
        const SyntheticCarrier.toolResult(
          toolCallId: 'call_text',
          content: 'plain text result',
        ),
        SyntheticCarrier.toolResult(
          toolCallId: 'call_img',
          content: 'Read path: /workspaces/.default/chart.png',
          attachments: [_base64Image('img-1', data: 'iVBORw==')],
        ),
      ];

      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-5',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
      );

      final input = (payload['input'] as List).cast<Map<String, dynamic>>();
      final textOutput = input.firstWhere(
        (item) =>
            item['type'] == 'function_call_output' &&
            item['call_id'] == 'call_text',
      );
      expect(textOutput['output'], 'plain text result');

      final imageOutput = input.firstWhere(
        (item) =>
            item['type'] == 'function_call_output' &&
            item['call_id'] == 'call_img',
      );
      expect(imageOutput['output'], [
        {
          'type': 'input_text',
          'text': 'Read path: /workspaces/.default/chart.png',
        },
        {
          'type': 'input_image',
          'image_url': 'data:image/png;base64,iVBORw==',
        },
      ]);

      final spec = adapter.buildPlannerRequestSpecFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-5',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
        runtimeConfig: runtimeConfig,
      );
      expect(spec, isA<ResponsesRequestSpec>());
    });
  });

  group('SdkChatCompletionsAdapter multimodal toolResult', () {
    const adapter = SdkChatCompletionsAdapter();

    test(
        'preserves assistant -> consecutive tool sequencing and flushes buffered images in one synthetic user message after the batch',
        () {
      final carriers = [
        const SyntheticCarrier.system('agent'),
        const SyntheticCarrier.user('Compare the screenshot and notes'),
        const RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          rawJson: {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'call_img_1',
                'type': 'function',
                'function': {
                  'name': 'Read',
                  'arguments': '{"file_path":"a.png"}',
                },
              },
              {
                'id': 'call_text_2',
                'type': 'function',
                'function': {
                  'name': 'Read',
                  'arguments': '{"file_path":"notes.txt"}',
                },
              },
              {
                'id': 'call_img_3',
                'type': 'function',
                'function': {
                  'name': 'mcp__srv__snap',
                  'arguments': '{}',
                },
              },
            ],
          },
        ),
        SyntheticCarrier.toolResult(
          toolCallId: 'call_img_1',
          content: 'Read path: /workspaces/.default/a.png',
          attachments: [_base64Image('img-1', data: 'QUFB')],
        ),
        const SyntheticCarrier.toolResult(
          toolCallId: 'call_text_2',
          content: 'notes content',
        ),
        SyntheticCarrier.toolResult(
          toolCallId: 'call_img_3',
          content: 'Remote MCP snapshot returned',
          attachments: [_base64Image('img-3', mime: 'image/webp', data: 'QkJC')],
        ),
        const SyntheticCarrier.user('follow up'),
      ];

      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-4o',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
      );

      final messages = (payload['messages'] as List).cast<Map<String, dynamic>>();
      expect(
        messages.map((m) => m['role']).toList(),
        ['system', 'user', 'assistant', 'tool', 'tool', 'tool', 'user', 'user'],
      );
      expect(messages[3], {
        'role': 'tool',
        'tool_call_id': 'call_img_1',
        'content': 'Read path: /workspaces/.default/a.png',
      });
      expect(messages[4], {
        'role': 'tool',
        'tool_call_id': 'call_text_2',
        'content': 'notes content',
      });
      expect(messages[5], {
        'role': 'tool',
        'tool_call_id': 'call_img_3',
        'content': 'Remote MCP snapshot returned',
      });

      final syntheticUser = messages[6];
      expect(syntheticUser['role'], 'user');
      final parts = (syntheticUser['content'] as List).cast<Map<String, dynamic>>();
      expect(parts, hasLength(3));
      expect(parts[0]['type'], 'text');
      expect(parts[0]['text'], contains('call_img_1'));
      expect(parts[0]['text'], contains('call_img_3'));
      expect(parts[1], {
        'type': 'image_url',
        'image_url': {'url': 'data:image/png;base64,QUFB'},
      });
      expect(parts[2], {
        'type': 'image_url',
        'image_url': {'url': 'data:image/webp;base64,QkJC'},
      });

      // Trailing user message remains after the flushed tool-image message.
      expect(messages[7], {'role': 'user', 'content': 'follow up'});

      final spec = adapter.buildPlannerRequestSpecFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-4o',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: true,
        runtimeConfig: runtimeConfig,
      );
      expect(spec, isA<ChatCompletionsRequestSpec>());
    });

    test('flushes buffered tool images at end of carrier list too', () {
      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: [
          const RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawJson: {
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': 'call_end',
                  'type': 'function',
                  'function': {'name': 'Read', 'arguments': '{}'},
                },
              ],
            },
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_end',
            content: 'Read image',
            attachments: [_base64Image('img-end', data: 'Q0ND')],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'deepseek-chat',
        availableTools: const <PlannerToolOption>[],
        parallelToolCalls: false,
      );

      final messages = (payload['messages'] as List).cast<Map<String, dynamic>>();
      expect(messages.map((m) => m['role']).toList(), ['assistant', 'tool', 'user']);
      final parts = (messages[2]['content'] as List).cast<Map<String, dynamic>>();
      expect(parts[1]['image_url']['url'], 'data:image/png;base64,Q0ND');
    });
  });
}
