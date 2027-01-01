import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/gemini_generate_content_adapter.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/planner_invariant_validator.dart';
import 'package:ai_chat/models/llm/raw_assistant_token_estimator.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

ChatAttachment _inlinePng(String id, String b64) {
  return ChatAttachment.image(
    localId: id,
    fileName: '$id.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
    providerFileRefJson: {'data_url': 'data:image/png;base64,$b64'},
  );
}

ChatAttachment _uploadedFileUri(String id, String fileUri) {
  return ChatAttachment(
    localId: id,
    kind: ChatAttachmentKind.image,
    source: ChatAttachmentSource.providerFile,
    fileName: '$id.jpg',
    mimeType: 'image/jpeg',
    status: ChatAttachmentStatus.ready,
    providerFileRefJson: {'file_uri': fileUri, 'mime_type': 'image/jpeg'},
  );
}

void main() {
  const resolver = ApiProtocolResolver();
  const adapter = GeminiGenerateContentAdapter();
  const runtimeConfig = LLMConfig(
    apiKey: 'gm-test-key',
    apiUrl: 'https://generativelanguage.googleapis.com',
    model: 'gemini-2.5-pro',
    apiStyle: ApiStyle.geminiGenerateContent,
  );

  group('ApiProtocolResolver Gemini support', () {
    test('detects explicit Gemini style from host and generateContent actions',
        () {
      expect(
        resolver.detectExplicitStyle(
          'https://generativelanguage.googleapis.com',
        ),
        ApiStyle.geminiGenerateContent,
      );
      expect(
        resolver.detectExplicitStyle(
          'https://proxy.example.com/v1beta/models/gemini-2.5-pro:generateContent',
        ),
        ApiStyle.geminiGenerateContent,
      );
      expect(
        resolver.detectExplicitStyle(
          'https://proxy.example.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
        ),
        ApiStyle.geminiGenerateContent,
      );
      // Explicit OpenAI-compatible path on Google's host stays chatCompletions.
      expect(
        resolver.detectExplicitStyle(
          'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
        ),
        ApiStyle.chatCompletions,
      );
      expect(
        ApiStyle.geminiGenerateContent.toChatTurnProviderStyle(),
        ChatTurnProviderStyle.geminiGenerateContent,
      );
    });

    test('builds generateContent and streamGenerateContent URIs cleanly', () {
      expect(
        resolver
            .buildGeminiGenerateContentUri(
              'https://generativelanguage.googleapis.com',
              modelName: 'gemini-2.5-pro',
              stream: false,
            )
            .toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent',
      );
      expect(
        resolver
            .buildGeminiGenerateContentUri(
              'https://generativelanguage.googleapis.com/v1beta',
              modelName: 'models/gemini-2.5-flash',
              stream: true,
            )
            .toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
      );
      // Already-explicit model URL preserves path and switches stream action cleanly.
      expect(
        resolver
            .buildGeminiGenerateContentUri(
              'https://proxy.example.com/custom/v1/models/gemini-2.5-pro:generateContent',
              modelName: 'ignored-when-explicit',
              stream: true,
            )
            .toString(),
        'https://proxy.example.com/custom/v1/models/gemini-2.5-pro:streamGenerateContent?alt=sse',
      );
      expect(
        resolver
            .buildGeminiGenerateContentUri(
              'https://proxy.example.com/custom/v1/models/gemini-2.5-pro:streamGenerateContent?alt=sse',
              modelName: 'ignored-when-explicit',
              stream: false,
            )
            .toString(),
        'https://proxy.example.com/custom/v1/models/gemini-2.5-pro:generateContent',
      );
    });
  });

  group('GeminiGenerateContentAdapter request serialization', () {
    test('declares expected capabilities and x-goog-api-key header', () {
      expect(adapter.style, ApiStyle.geminiGenerateContent);
      expect(adapter.capabilities.supportsPlannerStreaming, isTrue);
      expect(adapter.capabilities.supportsParallelToolCalls, isTrue);
      expect(adapter.capabilities.supportsImageInput, isTrue);
      expect(adapter.capabilities.supportsPreUploadedFiles, isTrue);
      expect(adapter.capabilities.supportsInlineBase64Images, isTrue);
      expect(adapter.capabilities.supportsRemoteImageUrl, isFalse);

      expect(adapter.buildHeaders(runtimeConfig), {
        'Content-Type': 'application/json',
        'x-goog-api-key': 'gm-test-key',
      });
    });

    test('builds chat request spec with systemInstruction and multimodal parts',
        () {
      final spec = adapter.buildChatRequestSpec(
        messages: [
          ChatMessage(text: 'Be concise.', role: MessageRole.system),
          ChatMessage(
            text: 'Describe both images',
            role: MessageRole.user,
            attachments: [
              _inlinePng('inline-1', 'AAAA'),
              _uploadedFileUri(
                'file-1',
                'https://generativelanguage.googleapis.com/v1beta/files/xyz',
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: 'Core prompt.'),
        modelName: 'gemini-2.5-pro',
        stream: false,
        runtimeConfig: runtimeConfig,
        requestOptions: const LlmRequestOptions(maxOutputTokens: 512),
      ) as JsonProtocolRequestSpec;

      expect(spec.headers['x-goog-api-key'], 'gm-test-key');
      expect(spec.payload['systemInstruction'], {
        'parts': [
          {'text': 'Core prompt.\n\nBe concise.'},
        ],
      });
      expect(spec.payload['generationConfig'], {'maxOutputTokens': 512});
      final contents = spec.payload['contents'] as List;
      expect(contents, hasLength(1));
      final userParts = (contents.single as Map)['parts'] as List;
      expect(userParts, [
        {'text': 'Describe both images'},
        {
          'inlineData': {'mimeType': 'image/png', 'data': 'AAAA'},
        },
        {
          'fileData': {
            'mimeType': 'image/jpeg',
            'fileUri':
                'https://generativelanguage.googleapis.com/v1beta/files/xyz',
          },
        },
      ]);
    });

    test(
        'builds planner payload with verbatim model splice, batched multimodal '
        'functionResponse, and sanitized tool schemas', () {
      final carriers = <PlannerContextCarrier>[
        const SyntheticCarrier.system('System rules'),
        SyntheticCarrier.user(
          'Inspect charts',
          attachments: [_inlinePng('u-img', 'BBBB')],
        ),
        const RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.geminiGenerateContent,
          rawJson: {
            'role': 'model',
            'parts': [
              {
                'text': 'Let me read both files.',
                'thought': true,
                'thoughtSignature': 'sig_think_1',
              },
              {
                'functionCall': {
                  'id': 'fc_1',
                  'name': 'Read',
                  'args': {'path': '/workspaces/.default/chart.png'},
                },
                'thoughtSignature': 'sig_fc_1',
              },
              {
                'functionCall': {
                  'name': 'Read',
                  'args': {'path': '/workspaces/.default/notes.txt'},
                },
              },
            ],
          },
        ),
        SyntheticCarrier.toolResult(
          toolCallId: 'fc_1',
          content: 'Loaded chart.png',
          attachments: [_inlinePng('tool-img', 'CCCC')],
        ),
        const SyntheticCarrier.toolResult(
          toolCallId: 'gemini_call_1',
          content: 'Notes content',
        ),
      ];

      // Invariant validator must accept paired Gemini tool calls (explicit & fallback ID).
      const PlannerInvariantValidator().validate(
        carriers: carriers,
        activeApiStyle: ChatTurnProviderStyle.geminiGenerateContent,
        currentTurnRunning: false,
      );

      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gemini-2.5-pro',
        availableTools: const [
          PlannerToolOption(
            name: 'Read',
            description: 'Read a file',
            inputSchema: {
              r'$schema': 'https://json-schema.org/draft/2020-12/schema',
              'type': 'object',
              'additionalProperties': false,
              'properties': {
                'path': {
                  'type': 'string',
                  'default': '/workspaces/.default/a.txt',
                  'title': 'File path',
                },
                'mode': {'const': 'raw'},
              },
              'required': ['path'],
            },
          ),
        ],
        parallelToolCalls: true,
      );

      expect(payload['systemInstruction'], {
        'parts': [
          {'text': 'System rules'},
        ],
      });

      final contents = (payload['contents'] as List).cast<Map<String, dynamic>>();
      expect(contents, hasLength(3));

      // Verbatim model splice preserves thought & thoughtSignature fields.
      expect(contents[1]['role'], 'model');
      final modelParts = contents[1]['parts'] as List;
      expect((modelParts[0] as Map)['thoughtSignature'], 'sig_think_1');
      expect((modelParts[1] as Map)['thoughtSignature'], 'sig_fc_1');

      // Consecutive tool results are batched into a single user turn.
      expect(contents[2]['role'], 'user');
      final frParts = contents[2]['parts'] as List;
      expect(frParts, hasLength(2));
      expect(frParts[0], {
        'functionResponse': {
          'id': 'fc_1',
          'name': 'Read',
          'response': {'result': 'Loaded chart.png'},
          'parts': [
            {
              'inlineData': {'mimeType': 'image/png', 'data': 'CCCC'},
            },
          ],
        },
      });
      expect(frParts[1], {
        'functionResponse': {
          'id': 'gemini_call_1',
          'name': 'Read',
          'response': {'result': 'Notes content'},
        },
      });

      // Tool schema strips unsupported Gemini keywords cleanly.
      final decl =
          ((payload['tools'] as List).single as Map)['functionDeclarations']
              as List;
      final params = (decl.single as Map)['parameters'] as Map<String, dynamic>;
      expect(params.containsKey(r'$schema'), isFalse);
      expect(params.containsKey('additionalProperties'), isFalse);
      final props = params['properties'] as Map<String, dynamic>;
      expect((props['path'] as Map).containsKey('default'), isFalse);
      expect((props['path'] as Map).containsKey('title'), isFalse);
      expect(props['mode'], {'enum': ['raw']});
    });
  });

  group('GeminiGenerateContentAdapter response parsing & snapshots', () {
    test('parses thinking, text, tool calls with fallback IDs, and usage', () {
      final responsePayload = <String, dynamic>{
        'responseId': 'resp_gm_1',
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'role': 'model',
              'parts': [
                {
                  'text': 'Step 1: inspect chart',
                  'thought': true,
                  'thoughtSignature': 'sig-a',
                },
                {'text': 'Checking now.'},
                {
                  'functionCall': {
                    'name': 'Read',
                    'args': {'path': '/workspaces/.default/chart.png'},
                  },
                },
              ],
            },
          },
        ],
        'usageMetadata': {
          'promptTokenCount': 120,
          'candidatesTokenCount': 40,
          'cachedContentTokenCount': 80,
        },
      };

      final decision = adapter.parseDecision(responsePayload)!;
      expect(decision.isTerminal, isFalse);
      expect(decision.assistantMessage, 'Checking now.');
      expect(decision.visibleReasoning, 'Step 1: inspect chart');
      expect(decision.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'gemini_call_0');
      expect(decision.toolCalls.single.toolName, 'Read');
      expect(
        decision.toolCalls.single.arguments,
        {'path': '/workspaces/.default/chart.png'},
      );
      expect(decision.providerState['response_id'], 'resp_gm_1');
      expect(
        (decision.providerState['usage_metadata'] as Map)['promptTokenCount'],
        120,
      );

      expect(adapter.extractNonStreamText(responsePayload), 'Checking now.');

      final choice = adapter.parsePlannerChoice(responsePayload);
      expect(choice?.toolName, 'Read');

      final raw = adapter.extractRawAssistantMessage(responsePayload)!;
      expect(raw['role'], 'model');
      expect((raw['parts'] as List), hasLength(3));
      expect(
        const RawAssistantTokenEstimator().estimate(raw),
        greaterThan(0),
      );
    });

    test('assembles raw Gemini model message from streaming snapshot', () {
      const snapshot = StreamingDecisionAccumulatorSnapshot(
        messageId: 'resp_stream_1',
        blocks: [
          StreamingContentBlockSnapshot(
            contentBlockId: 'b0',
            type: StreamingContentBlockType.thinking,
            text: 'Reasoning trace',
            metadataText: 'sig-thought',
            isStopped: true,
          ),
          StreamingContentBlockSnapshot(
            contentBlockId: 'b1',
            type: StreamingContentBlockType.text,
            text: 'Calling tool',
            isStopped: true,
          ),
          StreamingContentBlockSnapshot(
            contentBlockId: 'b2',
            type: StreamingContentBlockType.toolUse,
            toolUseId: 'fc_stream_0',
            toolName: 'Read',
            text: '{"path":"/workspaces/.default/a.png"}',
            metadataText: 'sig-fc',
            isStopped: true,
          ),
        ],
        providerState: {},
      );

      final raw = adapter.assembleRawFromStreamingSnapshot(snapshot)!;
      expect(raw, {
        'role': 'model',
        'parts': [
          {
            'text': 'Reasoning trace',
            'thought': true,
            'thoughtSignature': 'sig-thought',
          },
          {'text': 'Calling tool'},
          {
            'functionCall': {
              'id': 'fc_stream_0',
              'name': 'Read',
              'args': {'path': '/workspaces/.default/a.png'},
            },
            'thoughtSignature': 'sig-fc',
          },
        ],
      });
    });
  });
}
