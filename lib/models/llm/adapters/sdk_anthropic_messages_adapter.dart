import 'dart:convert';

import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart' as anthropic;

import '../../../services/attachments/chat_attachment_payload_codec.dart';
import '../../../services/chat_service.dart';
import '../../agent/model_tool_call.dart';
import '../../agent/model_turn_decision.dart';
import '../../agent/planner_tool_choice.dart';
import '../../agent/planner_tool_option.dart';
import '../../chat/chat_attachment.dart';
import '../../chat_message.dart';
import '../../context/planner_context_carrier.dart';
import '../llm_cache_request_options.dart';
import '../llm_cache_strategy.dart';
import '../llm_config.dart';
import '../llm_request_options.dart';
import '../runtime/protocol_request_spec.dart';
import '../streaming_decision_accumulator.dart';
import 'adapter_utils.dart';
import 'api_style_adapter.dart';
import '../api_protocol_resolver.dart';
import 'provider_capabilities.dart';

/// SDK-backed implementation of [ApiStyleAdapter] for the Anthropic Messages
/// protocol, powered by `anthropic_sdk_dart`.
///
/// This adapter uses the `anthropic_sdk_dart` package to build correct request
/// payloads and parse responses, avoiding manual JSON construction.
class SdkAnthropicMessagesAdapter extends ApiStyleAdapter {
  const SdkAnthropicMessagesAdapter();

  static const _ephemeralCacheControl = {'type': 'ephemeral'};

  /// Returns whether the configured URL is the direct Claude Messages service.
  static bool isNativeEndpoint(String apiUrl) {
    final endpoint = Uri.tryParse(apiUrl.trim());
    return endpoint?.scheme == 'https' && endpoint?.host == 'api.anthropic.com';
  }

  @override
  ApiStyle get style => ApiStyle.anthropicMessages;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
        supportsPlannerStreaming: true,
        supportsParallelToolCalls: true,
        supportsImageInput: true,
        supportsPreUploadedFiles: false,
        supportsInlineBase64Images: true,
        supportsRemoteImageUrl: false,
      );

  @override
  Map<String, String> buildHeaders(LLMConfig runtimeConfig) {
    return {
      'Content-Type': 'application/json',
      'x-api-key': runtimeConfig.apiKey,
      'anthropic-version': '2023-06-01',
    };
  }

  @override
  ProtocolRequestSpec buildChatRequestSpec({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required bool stream,
    required LLMConfig runtimeConfig,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    final request = _buildMessagesRequest(
      messages: messages,
      config: config,
      modelName: modelName,
      requestOptions: requestOptions,
    );
    return AnthropicMessagesRequestSpec(request: request);
  }

  @override
  Map<String, dynamic> buildChatPayload({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required bool stream,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    final request = _buildMessagesRequest(
      messages: messages,
      config: config,
      modelName: modelName,
      requestOptions: requestOptions,
    );
    return cleanNullsFromJson(request.toJson());
  }

  anthropic.MessageCreateRequest _buildMessagesRequest({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required LlmRequestOptions requestOptions,
  }) {
    final systemSegments = <String>[];
    final configuredSystemPrompt = config.systemPrompt.trim();
    if (configuredSystemPrompt.isNotEmpty) {
      systemSegments.add(configuredSystemPrompt);
    }

    final normalizedMessages = <Map<String, dynamic>>[];
    for (final message in messages) {
      final trimmedText = message.text.trim();
      if (trimmedText.isEmpty) continue;
      if (message.role == MessageRole.system) {
        systemSegments.add(trimmedText);
        continue;
      }
      normalizedMessages.add(_buildMessage(message));
    }

    final payload = <String, dynamic>{
      'model': modelName,
      if (systemSegments.isNotEmpty) 'system': systemSegments.join('\n\n'),
      'messages': normalizedMessages,
      if (requestOptions.maxOutputTokens != null)
        'max_tokens': requestOptions.maxOutputTokens,
      if (!requestOptions.allowReasoning ||
          requestOptions.reasoningEffort == 'none')
        'thinking': const {'type': 'disabled'}
      else if (requestOptions.reasoningEffort != null &&
          requestOptions.adaptiveThinking)
        'thinking': const {'type': 'adaptive'},
      if (requestOptions.reasoningEffort != null &&
          requestOptions.reasoningEffort != 'none')
        'output_config': {'effort': requestOptions.reasoningEffort},
    };
    _applyCacheHints(payload, requestOptions.cache);
    return anthropic.MessageCreateRequest.fromJson(payload);
  }

  Map<String, dynamic> _buildMessage(ChatMessage message) {
    final contextType = modelContextTypeOf(message);
    if (contextType == assistantToolUseContextType) {
      final providerCallId = providerCallIdOf(message);
      final toolName = toolNameOf(message);
      if (toolName != null && providerCallId != null) {
        return {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': providerCallId,
              'name': toolName,
              'input': toolArgumentsOf(message) ?? const {},
            },
          ],
        };
      }
    }
    if (contextType == userToolResultContextType) {
      final providerCallId = providerCallIdOf(message);
      if (providerCallId != null) {
        return {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': providerCallId,
              'content': [
                {'type': 'text', 'text': message.text},
              ],
            },
          ],
        };
      }
    }
    return {
      'role': message.role == MessageRole.assistant ? 'assistant' : 'user',
      'content': [
        {'type': 'text', 'text': message.text},
        ...ChatAttachmentPayloadCodec.imageAttachments(message.attachments)
            .map((attachment) {
          final imageReference =
              ChatAttachmentPayloadCodec.resolveImageReferenceForRuntime(
            attachment,
          );
          if (imageReference == null) {
            return null;
          }
          final dataUrlMatch = RegExp(
            r'^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$',
          ).firstMatch(imageReference);
          if (dataUrlMatch != null) {
            return <String, dynamic>{
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': dataUrlMatch.group(1),
                'data': dataUrlMatch.group(2),
              },
            };
          }
          return <String, dynamic>{
            'type': 'image',
            'source': {
              'type': 'url',
              'url': imageReference,
            },
          };
        }).whereType<Map<String, dynamic>>(),
      ],
    };
  }

  void _applyCacheHints(
    Map<String, dynamic> payload,
    LlmCacheRequestOptions cache,
  ) {
    if (cache.strategy != LlmCacheStrategy.providerHints) return;
    if (!cache.markStableSystemPrefix) return;

    final systemValue = payload['system'];
    if (systemValue is! String || systemValue.trim().isEmpty) return;

    payload['system'] = [
      {
        'type': 'text',
        'text': systemValue,
        'cache_control': {'type': 'ephemeral'},
      },
    ];
  }

  @override
  PlannerToolChoice? parsePlannerChoice(Map<String, dynamic> payload) {
    final content = payload['content'];
    if (content is! List) return null;
    for (final item in content) {
      if (item is! Map) continue;
      final normalizedItem = item.cast<String, dynamic>();
      if (normalizedItem['type'] == 'tool_use') {
        final toolName = normalizeText(normalizedItem['name']);
        final arguments = decodeToolArguments(normalizedItem['input']);
        if (toolName != null && arguments != null) {
          return PlannerToolChoice.callTool(
            toolName: toolName,
            arguments: arguments,
          );
        }
      }
      final response = _extractContentText(normalizedItem);
      if (response != null) {
        return PlannerToolChoice.respond(response);
      }
    }
    return null;
  }

  @override
  String extractNonStreamText(Map<String, dynamic> payload) {
    final content = payload['content'];
    if (content is! List) return '';
    final buffer = StringBuffer();
    for (final item in content) {
      if (item is! Map) continue;
      final text = _extractContentText(item.cast<String, dynamic>());
      if (text != null) buffer.write(text);
    }
    return buffer.toString();
  }

  @override
  ModelTurnDecision? parseDecision(Map<String, dynamic> payload) {
    final content = payload['content'];
    final providerState = <String, dynamic>{
      if (payload['id'] is String &&
          (payload['id'] as String).trim().isNotEmpty)
        'message_id': payload['id'],
      if (content is List)
        'content_blocks': content
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false),
    };
    if (content is! List) return null;

    final toolCalls = <ModelToolCall>[];
    final textBuffer = StringBuffer();
    final reasoningBuffer = StringBuffer();
    for (var i = 0; i < content.length; i++) {
      final item = content[i];
      if (item is! Map) continue;
      final normalizedItem = item.cast<String, dynamic>();
      if (normalizedItem['type'] == 'tool_use') {
        final toolName = normalizeText(normalizedItem['name']);
        final input = normalizedItem['input'];
        if (toolName == null || input is! Map) continue;
        toolCalls.add(
          ModelToolCall(
            providerCallId: normalizeText(normalizedItem['id']),
            toolName: toolName,
            arguments: input.cast<String, dynamic>(),
            sequence: i,
          ),
        );
        continue;
      }

      final type = normalizedItem['type'];
      if (type == 'thinking' || type == 'redacted_thinking') {
        final thinking = normalizeText(
          normalizedItem['thinking'] ?? normalizedItem['text'],
        );
        if (thinking != null) reasoningBuffer.write(thinking);
        continue;
      }

      final text = _extractContentTextPreserveWhitespace(normalizedItem);
      if (text != null) textBuffer.write(text);
    }

    final visibleReasoning =
        normalizeAggregatedText(reasoningBuffer.toString());

    if (toolCalls.isNotEmpty) {
      return ModelTurnDecision(
        toolCalls: toolCalls,
        assistantMessage: null,
        visibleReasoning: visibleReasoning,
        providerState: providerState,
        isTerminal: false,
      );
    }

    final assistantMessage = normalizeAggregatedText(textBuffer.toString());
    if (assistantMessage == null) return null;
    return ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: assistantMessage,
      visibleReasoning: visibleReasoning,
      providerState: providerState,
      isTerminal: true,
    );
  }

  String? _extractContentText(Map<String, dynamic> item) {
    final type = item['type'];
    if (type != 'text' && type != 'thinking' && type != 'redacted_thinking') {
      return null;
    }
    return normalizeText(item['text'] ?? item['thinking']);
  }

  String? _extractContentTextPreserveWhitespace(Map<String, dynamic> item) {
    final type = item['type'];
    if (type != 'text') return null;
    final value = item['text'];
    if (value is! String) return null;
    return value.trim().isEmpty ? null : value;
  }

  @override
  Map<String, dynamic>? extractRawAssistantMessage(
    Map<String, dynamic> responsePayload,
  ) {
    if (responsePayload['role'] != 'assistant') return null;
    final content = responsePayload['content'];
    if (content is! List || content.isEmpty) return null;
    return <String, dynamic>{
      'role': 'assistant',
      'content': List<dynamic>.from(content),
    };
  }

  @override
  Map<String, dynamic>? assembleRawFromStreamingSnapshot(
    StreamingDecisionAccumulatorSnapshot snapshot,
  ) {
    final blocks = <Map<String, dynamic>>[];

    final reasoning = snapshot.reasoning;
    if (reasoning != null && reasoning.isNotEmpty) {
      final signature =
          snapshot.providerState['anthropic_thinking_signature']?.toString() ??
              '';
      blocks.add({
        'type': 'thinking',
        'thinking': reasoning,
        'signature': signature,
      });
    }

    final text = snapshot.text;
    if (text != null && text.isNotEmpty) {
      blocks.add({'type': 'text', 'text': text});
    }

    for (final tc in snapshot.toolCalls) {
      if (tc.id == null || tc.toolName == null) continue;
      blocks.add({
        'type': 'tool_use',
        'id': tc.id,
        'name': tc.toolName,
        'input': _safeDecodeArgs(tc.argumentsBuffer),
      });
    }

    if (blocks.isEmpty) return null;
    return {'role': 'assistant', 'content': blocks};
  }

  Map<String, dynamic> _safeDecodeArgs(String raw) {
    if (raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return const {};
  }

  @override
  ProtocolRequestSpec buildPlannerRequestSpecFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    required LLMConfig runtimeConfig,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    final payload = buildPlannerPayloadFromCarriers(
      carriers: carriers,
      config: config,
      modelName: modelName,
      availableTools: availableTools,
      parallelToolCalls: parallelToolCalls,
      requestOptions: requestOptions,
      cacheTranscript: isNativeEndpoint(runtimeConfig.apiUrl),
    );
    return AnthropicMessagesRequestSpec(
      request: anthropic.MessageCreateRequest.fromJson(payload),
    );
  }

  /// [cacheTranscript] adds a moving breakpoint for native Claude Messages.
  @override
  Map<String, dynamic> buildPlannerPayloadFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
    bool cacheTranscript = false,
  }) {
    final systemSegments = <String>[];
    final messages = <Map<String, dynamic>>[];
    List<Map<String, dynamic>>? pendingToolResults;
    int? transcriptEnd;

    void flushPendingToolResults() {
      final blocks = pendingToolResults;
      if (blocks == null || blocks.isEmpty) {
        pendingToolResults = null;
        return;
      }
      messages.add({
        'role': 'user',
        'content': List<Map<String, dynamic>>.from(blocks),
      });
      pendingToolResults = null;
    }

    for (final carrier in carriers) {
      switch (carrier) {
        case SyntheticCarrier(role: SyntheticRole.system, :final content):
          flushPendingToolResults();
          if (content.trim().isNotEmpty) systemSegments.add(content);

        case SyntheticCarrier(role: SyntheticRole.user, :final content):
          flushPendingToolResults();
          if (carrier.isRuntimeReminder) transcriptEnd ??= messages.length;
          messages.add({
            'role': 'user',
            'content': _buildUserContentParts(
              content: content,
              attachments: carrier.attachments,
            ),
          });

        case SyntheticCarrier(
            role: SyntheticRole.toolResult,
            :final toolCallId,
            :final content,
          ):
          (pendingToolResults ??= <Map<String, dynamic>>[]).add({
            'type': 'tool_result',
            'tool_use_id': toolCallId,
            'content': [
              {'type': 'text', 'text': content},
            ],
          });

        case RawAssistantCarrier(:final rawJson):
          flushPendingToolResults();
          messages.add(Map<String, dynamic>.from(rawJson));
      }
    }

    flushPendingToolResults();
    final cache = requestOptions.cache;
    final markPrefix = cache.strategy == LlmCacheStrategy.providerHints &&
        cache.markStableSystemPrefix;
    if (cacheTranscript && markPrefix) {
      _markTranscriptBreakpoint(messages, transcriptEnd ?? messages.length);
    }

    final tools = availableTools
        .map((t) => <String, dynamic>{
              'name': t.name,
              'description': t.description,
              'input_schema': t.inputSchema,
            })
        .toList(growable: false);

    return <String, dynamic>{
      'model': modelName,
      if (systemSegments.isNotEmpty)
        'system': _plannerSystem(systemSegments, markPrefix: markPrefix),
      'messages': messages,
      if (requestOptions.maxOutputTokens != null)
        'max_tokens': requestOptions.maxOutputTokens,
      if (tools.isNotEmpty) 'tools': tools,
      if (tools.isNotEmpty && !parallelToolCalls)
        'tool_choice': const {
          'type': 'auto',
          'disable_parallel_tool_use': true
        },
      if (!requestOptions.allowReasoning ||
          requestOptions.reasoningEffort == 'none')
        'thinking': const {'type': 'disabled'}
      else if (requestOptions.reasoningEffort != null &&
          requestOptions.adaptiveThinking)
        'thinking': const {'type': 'adaptive'},
      if (requestOptions.reasoningEffort != null &&
          requestOptions.reasoningEffort != 'none')
        'output_config': {'effort': requestOptions.reasoningEffort},
    };
  }

  Object _plannerSystem(
    List<String> segments, {
    required bool markPrefix,
  }) {
    if (!markPrefix) return segments.join('\n\n');
    return [
      {
        'type': 'text',
        'text': segments.first,
        'cache_control': _ephemeralCacheControl,
      },
      if (segments.length > 1)
        {'type': 'text', 'text': '\n\n${segments.skip(1).join('\n\n')}'},
    ];
  }

  void _markTranscriptBreakpoint(
    List<Map<String, dynamic>> messages,
    int end,
  ) {
    // User text, images and complete tool-result batches are owned by this
    // request. Leave raw assistant messages, including signed thinking, intact.
    for (var index = end - 1; index >= 0; index--) {
      final message = messages[index];
      if (message['role'] != 'user') continue;
      final blocks = message['content'] as List<Map<String, dynamic>>;
      if (blocks.isEmpty) continue;
      blocks.last['cache_control'] = _ephemeralCacheControl;
      return;
    }
  }

  List<Map<String, dynamic>> _buildUserContentParts({
    required String content,
    required List<ChatAttachment> attachments,
  }) {
    final parts = <Map<String, dynamic>>[];
    if (content.trim().isNotEmpty) {
      parts.add({'type': 'text', 'text': content});
    }
    parts.addAll(
      ChatAttachmentPayloadCodec.imageAttachments(attachments)
          .map((attachment) {
        final imageReference =
            ChatAttachmentPayloadCodec.resolveImageReferenceForRuntime(
          attachment,
        );
        if (imageReference == null) {
          return null;
        }
        final dataUrlMatch = RegExp(
          r'^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$',
        ).firstMatch(imageReference);
        if (dataUrlMatch != null) {
          return <String, dynamic>{
            'type': 'image',
            'source': {
              'type': 'base64',
              'media_type': dataUrlMatch.group(1),
              'data': dataUrlMatch.group(2),
            },
          };
        }
        return <String, dynamic>{
          'type': 'image',
          'source': {
            'type': 'url',
            'url': imageReference,
          },
        };
      }).whereType<Map<String, dynamic>>(),
    );
    return parts;
  }
}
