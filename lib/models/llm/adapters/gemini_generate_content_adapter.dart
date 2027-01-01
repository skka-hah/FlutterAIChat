import 'dart:convert';

import '../../../services/attachments/chat_attachment_payload_codec.dart';
import '../../../services/chat_service.dart';
import '../../agent/model_tool_call.dart';
import '../../agent/model_turn_decision.dart';
import '../../agent/planner_tool_choice.dart';
import '../../agent/planner_tool_option.dart';
import '../../chat/chat_attachment.dart';
import '../../chat_message.dart';
import '../../context/planner_context_carrier.dart';
import '../api_protocol_resolver.dart';
import '../llm_config.dart';
import '../llm_request_options.dart';
import '../runtime/protocol_request_spec.dart';
import '../streaming_decision_accumulator.dart';
import '../streaming_message_event.dart';
import 'adapter_utils.dart';
import 'api_style_adapter.dart';
import 'provider_capabilities.dart';

/// Native Google Gemini `generateContent` / `streamGenerateContent` protocol
/// adapter supporting multimodal inputs, multimodal `functionResponse` parts,
/// thinking parts, `thoughtSignature` preservation, and pre-uploaded `fileData`.
class GeminiGenerateContentAdapter extends ApiStyleAdapter {
  const GeminiGenerateContentAdapter();

  static const Set<String> _unsupportedSchemaKeys = <String>{
    r'$schema',
    r'$id',
    r'$defs',
    r'$ref',
    r'$comment',
    'additionalProperties',
    'default',
    'examples',
    'title',
    'exclusiveMinimum',
    'exclusiveMaximum',
  };

  /// Deterministic fallback tool call ID when Gemini omits `functionCall.id`.
  static String fallbackToolCallId(int functionCallIndex) =>
      'gemini_call_$functionCallIndex';

  @override
  ApiStyle get style => ApiStyle.geminiGenerateContent;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
        supportsPlannerStreaming: true,
        supportsParallelToolCalls: true,
        supportsImageInput: true,
        supportsPreUploadedFiles: true,
        supportsInlineBase64Images: true,
        supportsRemoteImageUrl: false,
      );

  @override
  Map<String, String> buildHeaders(LLMConfig runtimeConfig) {
    return <String, String>{
      'Content-Type': 'application/json',
      'x-goog-api-key': runtimeConfig.apiKey,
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
    return JsonProtocolRequestSpec(
      payload: buildChatPayload(
        messages: messages,
        config: config,
        modelName: modelName,
        stream: stream,
        requestOptions: requestOptions,
      ),
      headers: buildHeaders(runtimeConfig),
    );
  }

  @override
  Map<String, dynamic> buildChatPayload({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required bool stream,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    final systemSegments = <String>[];
    final configuredSystem = config.systemPrompt.trim();
    if (configuredSystem.isNotEmpty) {
      systemSegments.add(configuredSystem);
    }

    final contents = <Map<String, dynamic>>[];
    for (final message in messages) {
      if (message.role == MessageRole.system) {
        final trimmed = message.text.trim();
        if (trimmed.isNotEmpty) {
          systemSegments.add(trimmed);
        }
        continue;
      }
      final role = message.role == MessageRole.assistant ? 'model' : 'user';
      final parts = <Map<String, dynamic>>[
        if (message.text.trim().isNotEmpty) <String, dynamic>{'text': message.text},
        if (role == 'user')
          ..._encodeImageAttachments(
            ChatAttachmentPayloadCodec.imageAttachments(message.attachments),
          ),
      ];
      if (parts.isEmpty) {
        continue;
      }
      contents.add(<String, dynamic>{
        'role': role,
        'parts': parts,
      });
    }

    return <String, dynamic>{
      if (systemSegments.isNotEmpty)
        'systemInstruction': <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': systemSegments.join('\n\n')},
          ],
        },
      'contents': contents,
      ..._buildGenerationConfigSection(requestOptions),
    };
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
    return JsonProtocolRequestSpec(
      payload: buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: modelName,
        availableTools: availableTools,
        parallelToolCalls: parallelToolCalls,
        requestOptions: requestOptions,
      ),
      headers: buildHeaders(runtimeConfig),
    );
  }

  @override
  Map<String, dynamic> buildPlannerPayloadFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    final systemSegments = <String>[];
    final configuredSystem = config.systemPrompt.trim();
    if (configuredSystem.isNotEmpty) {
      systemSegments.add(configuredSystem);
    }

    final contents = <Map<String, dynamic>>[];
    final callIdToToolName = <String, String>{};
    List<Map<String, dynamic>>? pendingFunctionResponses;

    void flushPendingFunctionResponses() {
      final batch = pendingFunctionResponses;
      if (batch == null || batch.isEmpty) {
        pendingFunctionResponses = null;
        return;
      }
      contents.add(<String, dynamic>{
        'role': 'user',
        'parts': List<Map<String, dynamic>>.from(batch),
      });
      pendingFunctionResponses = null;
    }

    for (final carrier in carriers) {
      switch (carrier) {
        case SyntheticCarrier(role: SyntheticRole.system, :final content):
          flushPendingFunctionResponses();
          final trimmed = content.trim();
          if (trimmed.isNotEmpty) {
            systemSegments.add(trimmed);
          }

        case SyntheticCarrier(
            role: SyntheticRole.user,
            :final content,
            :final attachments,
          ):
          flushPendingFunctionResponses();
          final parts = <Map<String, dynamic>>[
            if (content.isNotEmpty) <String, dynamic>{'text': content},
            ..._encodeImageAttachments(
              ChatAttachmentPayloadCodec.imageAttachments(attachments),
            ),
          ];
          if (parts.isNotEmpty) {
            contents.add(<String, dynamic>{
              'role': 'user',
              'parts': parts,
            });
          }

        case RawAssistantCarrier(:final rawJson):
          flushPendingFunctionResponses();
          _indexFunctionCallNames(rawJson, callIdToToolName);
          final rawCopy = Map<String, dynamic>.from(rawJson);
          rawCopy.putIfAbsent('role', () => 'model');
          contents.add(rawCopy);

        case SyntheticCarrier(
            role: SyntheticRole.toolResult,
            :final toolCallId,
            :final content,
            :final attachments,
          ):
          final normalizedCallId = normalizeText(toolCallId);
          final toolName = (normalizedCallId != null
                  ? callIdToToolName[normalizedCallId]
                  : null) ??
              'tool';
          final imageParts = _encodeImageAttachments(
            ChatAttachmentPayloadCodec.imageAttachments(attachments),
          );
          (pendingFunctionResponses ??= <Map<String, dynamic>>[]).add(
            <String, dynamic>{
              'functionResponse': <String, dynamic>{
                if (normalizedCallId != null) 'id': normalizedCallId,
                'name': toolName,
                'response': <String, dynamic>{'result': content},
                if (imageParts.isNotEmpty) 'parts': imageParts,
              },
            },
          );
      }
    }
    flushPendingFunctionResponses();

    return <String, dynamic>{
      if (systemSegments.isNotEmpty)
        'systemInstruction': <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': systemSegments.join('\n\n')},
          ],
        },
      'contents': contents,
      if (availableTools.isNotEmpty)
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{
            'functionDeclarations': <Map<String, dynamic>>[
              for (final tool in availableTools)
                <String, dynamic>{
                  'name': tool.name,
                  'description': tool.description,
                  'parameters': sanitizeGeminiSchema(tool.inputSchema),
                },
            ],
          },
        ],
      ..._buildGenerationConfigSection(requestOptions),
    };
  }

  @override
  PlannerToolChoice? parsePlannerChoice(Map<String, dynamic> payload) {
    final parts = _extractPrimaryParts(payload);
    if (parts == null) {
      return null;
    }

    final textBuffer = StringBuffer();
    for (final rawPart in parts) {
      if (rawPart is! Map) continue;
      final part = rawPart.cast<String, dynamic>();
      final functionCall = part['functionCall'];
      if (functionCall is Map) {
        final fc = functionCall.cast<String, dynamic>();
        final name = normalizeText(fc['name']);
        if (name != null) {
          final args = _decodeFunctionCallArgs(fc['args']);
          return PlannerToolChoice.callTool(
            toolName: name,
            arguments: args,
          );
        }
      }
      if (part['thought'] == true) {
        continue;
      }
      final text = part['text'];
      if (text is String && text.isNotEmpty) {
        textBuffer.write(text);
      }
    }

    final response = normalizeText(textBuffer.toString());
    if (response != null) {
      return PlannerToolChoice.respond(response);
    }
    return null;
  }

  @override
  ModelTurnDecision? parseDecision(Map<String, dynamic> payload) {
    final candidate = _extractPrimaryCandidate(payload);
    if (candidate == null) {
      return null;
    }
    final content = candidate['content'];
    if (content is! Map) {
      return null;
    }
    final parts = content['parts'];
    if (parts is! List) {
      return null;
    }

    final toolCalls = <ModelToolCall>[];
    final textBuffer = StringBuffer();
    final reasoningBuffer = StringBuffer();
    var fcIndex = 0;

    for (var i = 0; i < parts.length; i += 1) {
      final rawPart = parts[i];
      if (rawPart is! Map) continue;
      final part = rawPart.cast<String, dynamic>();

      final functionCall = part['functionCall'];
      if (functionCall is Map) {
        final fc = functionCall.cast<String, dynamic>();
        final name = normalizeText(fc['name']);
        if (name == null) continue;
        final callId = normalizeText(fc['id']) ?? fallbackToolCallId(fcIndex);
        fcIndex += 1;
        toolCalls.add(
          ModelToolCall(
            providerCallId: callId,
            toolName: name,
            arguments: _decodeFunctionCallArgs(fc['args']),
            sequence: i,
          ),
        );
        continue;
      }

      final text = part['text'];
      if (text is! String) {
        continue;
      }
      if (part['thought'] == true) {
        reasoningBuffer.write(text);
      } else {
        textBuffer.write(text);
      }
    }

    final assistantMessage = normalizeAggregatedText(textBuffer.toString());
    final visibleReasoning = normalizeAggregatedText(reasoningBuffer.toString());
    if (toolCalls.isEmpty &&
        assistantMessage == null &&
        visibleReasoning == null) {
      return null;
    }

    final providerState = <String, dynamic>{
      if (payload['responseId'] is String &&
          (payload['responseId'] as String).trim().isNotEmpty)
        'response_id': payload['responseId'],
      if (candidate['finishReason'] is String &&
          (candidate['finishReason'] as String).trim().isNotEmpty)
        'finish_reason': candidate['finishReason'],
      if (payload['usageMetadata'] is Map)
        'usage_metadata':
            Map<String, dynamic>.from(payload['usageMetadata'] as Map),
      'parts': parts
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false),
    };

    return ModelTurnDecision(
      toolCalls: toolCalls,
      assistantMessage: assistantMessage,
      visibleReasoning: visibleReasoning,
      providerState: providerState,
      isTerminal: toolCalls.isEmpty,
    );
  }

  @override
  String extractNonStreamText(Map<String, dynamic> payload) {
    final parts = _extractPrimaryParts(payload);
    if (parts == null) {
      return '';
    }
    final buffer = StringBuffer();
    for (final rawPart in parts) {
      if (rawPart is! Map) continue;
      if (rawPart['thought'] == true) continue;
      final text = rawPart['text'];
      if (text is String) {
        buffer.write(text);
      }
    }
    return buffer.toString();
  }

  @override
  Map<String, dynamic>? extractRawAssistantMessage(
    Map<String, dynamic> responsePayload,
  ) {
    final candidate = _extractPrimaryCandidate(responsePayload);
    if (candidate == null) {
      return null;
    }
    final content = candidate['content'];
    if (content is! Map) {
      return null;
    }
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty) {
      return null;
    }
    final normalizedParts = parts
        .whereType<Map>()
        .map((part) => Map<String, dynamic>.from(part))
        .toList(growable: false);
    if (normalizedParts.isEmpty) {
      return null;
    }
    return <String, dynamic>{
      'role': normalizeText(content['role']) ?? 'model',
      'parts': normalizedParts,
    };
  }

  @override
  Map<String, dynamic>? assembleRawFromStreamingSnapshot(
    StreamingDecisionAccumulatorSnapshot snapshot,
  ) {
    final parts = <Map<String, dynamic>>[];
    var fcIndex = 0;

    for (final block in snapshot.blocks) {
      final signature = normalizeText(block.metadataText);
      switch (block.type) {
        case StreamingContentBlockType.thinking:
          if (block.text.isEmpty && signature == null) continue;
          parts.add(<String, dynamic>{
            'text': block.text,
            'thought': true,
            if (signature != null) 'thoughtSignature': signature,
          });
        case StreamingContentBlockType.text:
          if (block.text.isEmpty && signature == null) continue;
          parts.add(<String, dynamic>{
            'text': block.text,
            if (signature != null) 'thoughtSignature': signature,
          });
        case StreamingContentBlockType.toolUse:
          final name = normalizeText(block.toolName);
          if (name == null) continue;
          final callId =
              normalizeText(block.toolUseId) ?? fallbackToolCallId(fcIndex);
          fcIndex += 1;
          parts.add(<String, dynamic>{
            'functionCall': <String, dynamic>{
              'id': callId,
              'name': name,
              'args': _safeDecodeArgs(block.text),
            },
            if (signature != null) 'thoughtSignature': signature,
          });
      }
    }

    if (parts.isEmpty) {
      return null;
    }
    return <String, dynamic>{
      'role': 'model',
      'parts': parts,
    };
  }

  /// Sanitizes a JSON Schema map to strip keywords rejected by Gemini's
  /// `functionDeclarations[].parameters` schema validator.
  static Map<String, dynamic> sanitizeGeminiSchema(Map<String, dynamic> schema) {
    final cleaned = _sanitizeSchemaNode(schema);
    if (cleaned.isEmpty) {
      return const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      };
    }
    return cleaned;
  }

  static Map<String, dynamic> _sanitizeSchemaNode(Map<String, dynamic> node) {
    final result = <String, dynamic>{};
    for (final entry in node.entries) {
      if (_unsupportedSchemaKeys.contains(entry.key) || entry.value == null) {
        continue;
      }
      final key = entry.key;
      final value = entry.value;
      if (key == 'const') {
        result['enum'] = <dynamic>[value];
        continue;
      }
      if (key == 'properties' && value is Map) {
        final props = <String, dynamic>{};
        for (final propEntry in value.entries) {
          if (propEntry.value is Map) {
            props[propEntry.key.toString()] = _sanitizeSchemaNode(
              Map<String, dynamic>.from(propEntry.value as Map),
            );
          }
        }
        result['properties'] = props;
        continue;
      }
      if (key == 'items' && value is Map) {
        result['items'] = _sanitizeSchemaNode(
          Map<String, dynamic>.from(value),
        );
        continue;
      }
      if ((key == 'anyOf' || key == 'oneOf' || key == 'allOf') &&
          value is List) {
        result[key] = value
            .whereType<Map>()
            .map((item) => _sanitizeSchemaNode(Map<String, dynamic>.from(item)))
            .toList(growable: false);
        continue;
      }
      if (value is Map) {
        result[key] = _sanitizeSchemaNode(Map<String, dynamic>.from(value));
      } else if (value is List) {
        result[key] = value.map((item) {
          if (item is Map) {
            return _sanitizeSchemaNode(Map<String, dynamic>.from(item));
          }
          return item;
        }).toList(growable: false);
      } else {
        result[key] = value;
      }
    }
    return result;
  }

  static Map<String, dynamic> _buildGenerationConfigSection(
    LlmRequestOptions requestOptions,
  ) {
    final generationConfig = <String, dynamic>{
      if (requestOptions.maxOutputTokens != null)
        'maxOutputTokens': requestOptions.maxOutputTokens,
    };
    if (generationConfig.isEmpty) {
      return const <String, dynamic>{};
    }
    return <String, dynamic>{'generationConfig': generationConfig};
  }

  static List<Map<String, dynamic>> _encodeImageAttachments(
    List<ChatAttachment> attachments,
  ) {
    final parts = <Map<String, dynamic>>[];
    for (final attachment in attachments) {
      final fileUri = normalizeText(attachment.providerFileRefJson?['file_uri']);
      if (fileUri != null) {
        final mimeType = normalizeText(
              attachment.providerFileRefJson?['mime_type'],
            ) ??
            normalizeText(attachment.mimeType) ??
            'image/png';
        parts.add(<String, dynamic>{
          'fileData': <String, dynamic>{
            'mimeType': mimeType,
            'fileUri': fileUri,
          },
        });
        continue;
      }

      final ref =
          ChatAttachmentPayloadCodec.resolveImageReferenceForRuntime(attachment);
      if (ref == null) continue;
      final parsedDataUrl = _parseDataUrl(ref);
      if (parsedDataUrl == null) {
        // Native Gemini does not accept arbitrary remote image URLs in inlineData.
        continue;
      }
      parts.add(<String, dynamic>{
        'inlineData': <String, dynamic>{
          'mimeType': parsedDataUrl.mimeType,
          'data': parsedDataUrl.base64Data,
        },
      });
    }
    return parts;
  }

  static ({String mimeType, String base64Data})? _parseDataUrl(String dataUrl) {
    final trimmed = dataUrl.trim();
    if (!trimmed.startsWith('data:')) {
      return null;
    }
    final markerIndex = trimmed.indexOf(';base64,');
    if (markerIndex <= 5) {
      return null;
    }
    final mimeType = trimmed.substring(5, markerIndex).trim();
    final base64Data = trimmed.substring(markerIndex + ';base64,'.length).trim();
    if (mimeType.isEmpty || base64Data.isEmpty) {
      return null;
    }
    return (mimeType: mimeType, base64Data: base64Data);
  }

  static void _indexFunctionCallNames(
    Map<String, dynamic> rawJson,
    Map<String, String> callIdToToolName,
  ) {
    final parts = rawJson['parts'];
    if (parts is! List) return;
    var fcIndex = 0;
    for (final rawPart in parts) {
      if (rawPart is! Map) continue;
      final fc = rawPart['functionCall'];
      if (fc is! Map) continue;
      final name = normalizeText(fc['name']);
      if (name == null) continue;
      final explicitId = normalizeText(fc['id']);
      final resolvedId = explicitId ?? fallbackToolCallId(fcIndex);
      callIdToToolName[resolvedId] = name;
      fcIndex += 1;
    }
  }

  static Map<String, dynamic>? _extractPrimaryCandidate(
    Map<String, dynamic> payload,
  ) {
    final candidates = payload['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      return null;
    }
    final first = candidates.first;
    if (first is! Map) {
      return null;
    }
    return first.cast<String, dynamic>();
  }

  static List<dynamic>? _extractPrimaryParts(Map<String, dynamic> payload) {
    final candidate = _extractPrimaryCandidate(payload);
    if (candidate == null) {
      return null;
    }
    final content = candidate['content'];
    if (content is! Map) {
      return null;
    }
    final parts = content['parts'];
    if (parts is! List) {
      return null;
    }
    return parts;
  }

  static Map<String, dynamic> _decodeFunctionCallArgs(dynamic rawArgs) {
    if (rawArgs is Map) {
      return Map<String, dynamic>.from(rawArgs);
    }
    if (rawArgs is String) {
      return _safeDecodeArgs(rawArgs);
    }
    return const <String, dynamic>{};
  }

  static Map<String, dynamic> _safeDecodeArgs(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return const <String, dynamic>{};
  }
}
