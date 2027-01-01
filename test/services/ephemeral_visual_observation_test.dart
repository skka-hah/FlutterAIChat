import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/tool/ephemeral_visual_observation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EphemeralVisualObservation & EphemeralToolVisualBuffer', () {
    test('extracts flat and nested ephemeral image payloads and strips base64 for DB persistence',
        () {
      const flatResult = ToolResult(
        toolName: 'inspect_canvas',
        status: ToolExecutionStatus.success,
        summary: 'Captured frame',
        data: {
          'output': 'frame text',
          'imageBase64': 'QUJDRA==',
          'imageMime': 'image/jpeg',
          'imageWidth': 720,
          'imageHeight': 1080,
          'somAnnotated': true,
        },
      );

      final obs = EphemeralVisualObservation.tryExtractFromData(
        flatResult.data,
        toolName: flatResult.toolName,
        toolCallId: 'call_flat',
      );
      expect(obs, isNotNull);
      expect(obs!.mimeType, 'image/jpeg');
      expect(obs.base64Data, 'QUJDRA==');
      expect(obs.width, 720);
      expect(obs.height, 1080);
      expect(obs.somAnnotated, isTrue);
      expect(obs.markerText, '[visual screenshot attached: 720x1080, SoM]');

      final stripped = EphemeralVisualObservation.stripFromToolResult(flatResult);
      expect(stripped.data.containsKey('imageBase64'), isFalse);
      expect(stripped.data['hasVisualImage'], isTrue);
      expect(stripped.data['imageWidth'], 720);
      expect(stripped.data['imageHeight'], 1080);
      expect(stripped.data['imageMime'], 'image/jpeg');
      expect(stripped.data['somAnnotated'], isTrue);

      final nestedObs = EphemeralVisualObservation.tryExtractFromData(
        const {
          'ephemeralImage': {
            'base64': 'data:image/png;base64,iVBORw0KGgo=',
            'width': 512,
            'height': 512,
          },
        },
        toolName: 'custom_visual_tool',
        toolCallId: 'call_nested',
      );
      expect(nestedObs, isNotNull);
      expect(nestedObs!.mimeType, 'image/png');
      expect(nestedObs.base64Data, 'iVBORw0KGgo=');
      expect(nestedObs.markerText, '[visual screenshot attached: 512x512]');

      final strippedNested = EphemeralVisualObservation.stripFromData(const {
        'ephemeralImage': {
          'base64': 'iVBORw0KGgo=',
          'mimeType': 'image/png',
        },
      });
      expect(strippedNested.containsKey('ephemeralImage'), isFalse);
      expect(strippedNested['hasVisualImage'], isTrue);
    });

    test('ToolResultContextProjector strips base64 and appends concise marker',
        () {
      const projector = ToolResultContextProjector();
      const rawBase64 = 'SUPER_SECRET_RAW_BASE64_BYTES_99999';
      final projected = projector.projectToContextText(
        const ToolResult(
          toolName: 'custom_tool',
          status: ToolExecutionStatus.success,
          data: {
            'imageBase64': rawBase64,
            'imageMime': 'image/jpeg',
            'imageWidth': 640,
            'imageHeight': 960,
          },
        ),
      );
      expect(projected, '[visual screenshot attached: 640x960]');
      expect(projected, isNot(contains(rawBase64)));
    });

    test('sliding window evicts older frames and respects supportsImageInput across all SDK adapters',
        () {
      final buffer = EphemeralToolVisualBuffer(maxFrames: 2);
      buffer.record(
        const EphemeralVisualObservation(
          toolCallId: 'c1',
          toolName: 'visual_tool',
          mimeType: 'image/jpeg',
          base64Data: 'OLD_FRAME_1',
          width: 400,
          height: 800,
        ),
      );
      buffer.record(
        const EphemeralVisualObservation(
          toolCallId: 'c2',
          toolName: 'visual_tool',
          mimeType: 'image/jpeg',
          base64Data: 'FRAME_2',
          width: 400,
          height: 800,
        ),
      );
      buffer.record(
        const EphemeralVisualObservation(
          toolCallId: 'c3',
          toolName: 'visual_tool',
          mimeType: 'image/png',
          base64Data: 'FRAME_3',
          width: 400,
          height: 800,
        ),
      );

      expect(buffer.length, 2);
      expect(buffer.forToolCallId('c1'), isNull);
      expect(buffer.forToolCallId('c2'), isNotNull);
      expect(buffer.forToolCallId('c3'), isNotNull);

      final carriers = buffer.attachToCarriers(const [
        SyntheticCarrier.user('Inspect'),
        SyntheticCarrier.toolResult(toolCallId: 'c1', content: 'text 1'),
        SyntheticCarrier.toolResult(toolCallId: 'c2', content: 'text 2'),
        SyntheticCarrier.toolResult(toolCallId: 'c3', content: 'text 3'),
      ]);
      final config = ChatConfig(systemPrompt: 'sys');

      // 1. SdkAnthropicMessagesAdapter: embeds image blocks directly inside tool_result
      final anthropicOn =
          const SdkAnthropicMessagesAdapter().buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: 'claude-sonnet-4-6',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: true),
      );
      expect(anthropicOn.toString(), isNot(contains('OLD_FRAME_1')));
      expect(anthropicOn.toString(), contains('FRAME_2'));
      expect(anthropicOn.toString(), contains('FRAME_3'));

      final anthropicOff =
          const SdkAnthropicMessagesAdapter().buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: 'text-only',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: false),
      );
      expect(anthropicOff.toString(), isNot(contains('FRAME_2')));
      expect(anthropicOff.toString(), isNot(contains('FRAME_3')));

      final anthropicUnknown =
          const SdkAnthropicMessagesAdapter().buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: 'unknown-text-model',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: null),
      );
      expect(anthropicUnknown.toString(), isNot(contains('FRAME_2')));

      // 2. SdkResponsesAdapter: keeps function_call_output string and appends input_image user message
      final responsesOn =
          const SdkResponsesAdapter().buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: 'gpt-5.4',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: true),
      );
      final responseItems = responsesOn['input'] as List;
      expect((responseItems.last as Map)['role'], 'user');
      expect(responsesOn.toString(), isNot(contains('OLD_FRAME_1')));
      expect(responsesOn.toString(), contains('FRAME_2'));
      expect(responsesOn.toString(), contains('FRAME_3'));

      final responsesOff =
          const SdkResponsesAdapter().buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: 'deepseek-v4-pro',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: false),
      );
      expect((responsesOff['input'] as List).last['type'], 'function_call_output');
      expect(responsesOff.toString(), isNot(contains('FRAME_2')));

      // 3. SdkChatCompletionsAdapter: preserves strict tool_call adjacency and appends user visual message
      final chatCarriers = <PlannerContextCarrier>[
        const SyntheticCarrier.user('Inspect'),
        const RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          rawJson: {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'c2',
                'type': 'function',
                'function': {'name': 'visual_tool', 'arguments': '{}'},
              },
              {
                'id': 'c3',
                'type': 'function',
                'function': {'name': 'visual_tool', 'arguments': '{}'},
              },
            ],
          },
        ),
        ...carriers.skip(2),
      ];
      final sdkChatOn =
          const SdkChatCompletionsAdapter().buildPlannerPayloadFromCarriers(
        carriers: chatCarriers,
        config: config,
        modelName: 'gpt-5.4',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: true),
      );
      final chatMsgs = sdkChatOn['messages'] as List;
      expect(chatMsgs[2]['role'], 'tool');
      expect(chatMsgs[2]['content'], isA<String>());
      expect(chatMsgs[3]['role'], 'tool');
      expect(chatMsgs[4]['role'], 'user');
      expect(sdkChatOn.toString(), contains('FRAME_2'));
      expect(sdkChatOn.toString(), contains('FRAME_3'));
      expect(sdkChatOn.toString(), isNot(contains('OLD_FRAME_1')));

      final sdkChatOff =
          const SdkChatCompletionsAdapter().buildPlannerPayloadFromCarriers(
        carriers: chatCarriers,
        config: config,
        modelName: 'deepseek-v4-pro',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: false),
      );
      expect((sdkChatOff['messages'] as List).last['role'], 'tool');
      expect(sdkChatOff.toString(), isNot(contains('FRAME_2')));
    });
  });
}
