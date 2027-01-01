import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../adapters/gemini_generate_content_adapter.dart';
import '../api_protocol_resolver.dart';
import '../llm_cache_usage.dart';
import '../llm_config.dart';
import '../llm_network_error.dart';
import '../llm_usage_extractor.dart';
import '../streaming_message_event.dart';
import 'llm_http_transport.dart';
import 'protocol_execution_runtime.dart';
import 'protocol_request_spec.dart';

/// Protocol execution runtime for native Google Gemini
/// `generateContent` (non-streaming) and `streamGenerateContent?alt=sse`
/// (SSE streaming) endpoints.
class GeminiGenerateContentRuntime extends ProtocolExecutionRuntime {
  GeminiGenerateContentRuntime({
    http.Client? httpClient,
    http.Client Function()? streamClientFactory,
    ApiProtocolResolver protocolResolver = const ApiProtocolResolver(),
    Duration connectTimeout = kDefaultLlmConnectTimeout,
  })  : _httpClient = httpClient,
        _streamClientFactory = streamClientFactory,
        _protocolResolver = protocolResolver,
        _connectTimeout = connectTimeout;

  final http.Client? _httpClient;
  final http.Client Function()? _streamClientFactory;
  final ApiProtocolResolver _protocolResolver;
  final Duration _connectTimeout;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) async {
    final spec = requestSpec as JsonProtocolRequestSpec;
    final uri = _protocolResolver.buildGeminiGenerateContentUri(
      runtimeConfig.apiUrl,
      modelName: runtimeConfig.model,
      stream: false,
    );
    if (_httpClient == null) {
      await ensureLlmNetworkAvailableIfSupported(uri);
    }

    final ownedClient = _httpClient == null
        ? createLlmHttpClient(connectTimeout: _connectTimeout)
        : null;
    final client = _httpClient ?? ownedClient!;
    try {
      final http.Response response;
      try {
        response = await client
            .post(
              uri,
              headers: _effectiveHeaders(spec.headers, runtimeConfig),
              body: jsonEncode(spec.payload),
            )
            .timeout(timeout);
      } catch (error) {
        throw wrapLlmTransportError(
          error,
          phase: LlmRequestPhase.waitingFirstByte,
          host: uri.host,
          timeoutDuration: timeout,
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final fallbackJson = decodeNonSseFallbackPayload(
          responseText: utf8.decode(response.bodyBytes, allowMalformed: true),
          statusCode: response.statusCode,
          reasonPhrase: response.reasonPhrase,
          retryAfterHeader: response.headers['retry-after'],
          host: uri.host,
        );
        throw extractHttpFallbackError(fallbackJson, fallbackHost: uri.host) ??
            LlmNetworkException(
              kind: LlmFailureClassifier.fromHttpStatus(
                statusCode: response.statusCode,
              ).kind,
              phase: LlmRequestPhase.responseBody,
              httpStatus: response.statusCode,
              host: uri.host,
              detail: 'Model request failed (HTTP ${response.statusCode})',
            );
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        throw const FormatException('Invalid Gemini generateContent response');
      }
      final payload = Map<String, dynamic>.from(decoded);
      return ProtocolExecutionResult(
        rawResponseJson: payload,
        cacheUsage: LlmUsageExtractor.extract(payload),
      );
    } finally {
      ownedClient?.close();
    }
  }

  @override
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    Future<void>? abortTrigger,
  }) async {
    final spec = requestSpec as JsonProtocolRequestSpec;
    final uri = _protocolResolver.buildGeminiGenerateContentUri(
      runtimeConfig.apiUrl,
      modelName: runtimeConfig.model,
      stream: true,
    );
    final streamedResponse = await sendLlmStreamRequest(
      uri: uri,
      headers: _effectiveHeaders(spec.headers, runtimeConfig),
      body: jsonEncode(spec.payload),
      idleTimeout: idleTimeout,
      connectTimeout: _connectTimeout,
      injectedClient: _httpClient,
      streamClientFactory: _streamClientFactory,
      abortTrigger: abortTrigger,
    );

    final contentType = streamedResponse.headers['content-type'] ?? '';
    final isErrorStatus =
        streamedResponse.statusCode < 200 || streamedResponse.statusCode >= 300;
    if (isErrorStatus ||
        !contentType.toLowerCase().contains('text/event-stream')) {
      final responseText =
          await streamedResponse.stream.bytesToString().timeout(idleTimeout);
      final fallbackJson = decodeNonSseFallbackPayload(
        responseText: responseText,
        statusCode: streamedResponse.statusCode,
        reasonPhrase: streamedResponse.reasonPhrase,
        retryAfterHeader: streamedResponse.headers['retry-after'],
        host: uri.host,
        includeStatusOnSuccess: true,
      );
      return ProtocolStreamExecutionResult(
        events: const Stream.empty(),
        nonStreamingFallbackJson: fallbackJson,
        cacheUsage: LlmUsageExtractor.extract(fallbackJson),
      );
    }

    LlmCacheUsage? collectedUsage;
    ProtocolStreamTermination? termination;
    return ProtocolStreamExecutionResult(
      events: _adaptSseStream(
        streamedResponse: streamedResponse,
        onUsageExtracted: (usage) => collectedUsage = usage,
        onOutputLength: () =>
            termination = ProtocolStreamTermination.outputLength,
      ).timeout(idleTimeout),
      readStreamUsage: () => collectedUsage,
      readStreamTermination: () => termination,
    );
  }

  Stream<StreamingMessageEvent> _adaptSseStream({
    required http.StreamedResponse streamedResponse,
    required void Function(LlmCacheUsage usage) onUsageExtracted,
    required void Function() onOutputLength,
  }) async* {
    String? messageId;
    var startedMessage = false;
    String? activeThinkingBlockId;
    String? activeTextBlockId;
    var thinkingBlockCount = 0;
    var textBlockCount = 0;
    var toolCallCount = 0;
    String? lastFinishReason;
    Map<String, dynamic>? lastUsageMetadata;

    StreamingMessageEvent? closeActiveThinking() {
      final blockId = activeThinkingBlockId;
      final currentMessageId = messageId;
      if (blockId == null || currentMessageId == null) return null;
      activeThinkingBlockId = null;
      return StreamingContentBlockStopEvent(
        messageId: currentMessageId,
        contentBlockId: blockId,
      );
    }

    StreamingMessageEvent? closeActiveText() {
      final blockId = activeTextBlockId;
      final currentMessageId = messageId;
      if (blockId == null || currentMessageId == null) return null;
      activeTextBlockId = null;
      return StreamingContentBlockStopEvent(
        messageId: currentMessageId,
        contentBlockId: blockId,
      );
    }

    await for (final line in streamedResponse.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      final trimmedLine = line.trim();
      if (trimmedLine.isEmpty || !trimmedLine.startsWith('data:')) {
        continue;
      }
      final dataPayload = trimmedLine.substring('data:'.length).trim();
      if (dataPayload.isEmpty || dataPayload == '[DONE]') {
        continue;
      }

      final dynamic decoded;
      try {
        decoded = jsonDecode(dataPayload);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) {
        continue;
      }
      final chunk = Map<String, dynamic>.from(decoded);

      final extractedUsage = LlmUsageExtractor.extract(chunk);
      if (extractedUsage != null) {
        onUsageExtracted(extractedUsage);
      }
      if (chunk['usageMetadata'] is Map) {
        lastUsageMetadata =
            Map<String, dynamic>.from(chunk['usageMetadata'] as Map);
      }

      final responseId = _nonEmptyString(chunk['responseId']);
      messageId ??= responseId ?? 'gemini_msg';
      if (!startedMessage) {
        startedMessage = true;
        yield StreamingMessageStartEvent(
          messageId: messageId,
          providerMetadata: <String, dynamic>{
            if (responseId != null) 'response_id': responseId,
          },
        );
      }

      final candidates = chunk['candidates'];
      if (candidates is! List || candidates.isEmpty) {
        continue;
      }
      final firstCandidate = candidates.first;
      if (firstCandidate is! Map) {
        continue;
      }

      final finishReason = _nonEmptyString(firstCandidate['finishReason']);
      if (finishReason != null) {
        lastFinishReason = finishReason;
        if (finishReason == 'MAX_TOKENS') {
          onOutputLength();
        }
      }

      final content = firstCandidate['content'];
      if (content is! Map) {
        continue;
      }
      final parts = content['parts'];
      if (parts is! List) {
        continue;
      }

      for (final rawPart in parts) {
        if (rawPart is! Map) continue;
        final part = rawPart.cast<String, dynamic>();
        final thoughtSignature = _nonEmptyString(part['thoughtSignature']);

        final functionCall = part['functionCall'];
        if (functionCall is Map) {
          if (closeActiveThinking() case final stop?) yield stop;
          if (closeActiveText() case final stop?) yield stop;
          final fc = functionCall.cast<String, dynamic>();
          final toolName = _nonEmptyString(fc['name']);
          if (toolName == null) continue;
          final callId = _nonEmptyString(fc['id']) ??
              GeminiGenerateContentAdapter.fallbackToolCallId(toolCallCount);
          final blockId = '$messageId:tool:$toolCallCount';
          toolCallCount += 1;
          final rawArgs = fc['args'];
          final argsMap = rawArgs is Map
              ? Map<String, dynamic>.from(rawArgs)
              : const <String, dynamic>{};
          yield StreamingContentBlockStartEvent(
            messageId: messageId,
            contentBlockId: blockId,
            blockType: StreamingContentBlockType.toolUse,
            toolUseId: callId,
            toolName: toolName,
          );
          yield StreamingContentBlockDeltaEvent(
            messageId: messageId,
            contentBlockId: blockId,
            deltaType: StreamingContentDeltaType.inputJson,
            value: jsonEncode(argsMap),
          );
          if (thoughtSignature != null) {
            yield StreamingContentBlockDeltaEvent(
              messageId: messageId,
              contentBlockId: blockId,
              deltaType: StreamingContentDeltaType.signature,
              value: thoughtSignature,
            );
          }
          yield StreamingContentBlockStopEvent(
            messageId: messageId,
            contentBlockId: blockId,
          );
          continue;
        }

        if (part['thought'] == true) {
          if (closeActiveText() case final stop?) yield stop;
          if (activeThinkingBlockId == null) {
            activeThinkingBlockId =
                '$messageId:thinking:${thinkingBlockCount++}';
            yield StreamingContentBlockStartEvent(
              messageId: messageId,
              contentBlockId: activeThinkingBlockId!,
              blockType: StreamingContentBlockType.thinking,
            );
          }
          final text = part['text'];
          if (text is String && text.isNotEmpty) {
            yield StreamingContentBlockDeltaEvent(
              messageId: messageId,
              contentBlockId: activeThinkingBlockId!,
              deltaType: StreamingContentDeltaType.thinking,
              value: text,
            );
          }
          if (thoughtSignature != null) {
            yield StreamingContentBlockDeltaEvent(
              messageId: messageId,
              contentBlockId: activeThinkingBlockId!,
              deltaType: StreamingContentDeltaType.signature,
              value: thoughtSignature,
            );
          }
          continue;
        }

        final text = part['text'];
        if (text is String) {
          if (closeActiveThinking() case final stop?) yield stop;
          if (activeTextBlockId == null) {
            activeTextBlockId = '$messageId:text:${textBlockCount++}';
            yield StreamingContentBlockStartEvent(
              messageId: messageId,
              contentBlockId: activeTextBlockId!,
              blockType: StreamingContentBlockType.text,
            );
          }
          if (text.isNotEmpty) {
            yield StreamingContentBlockDeltaEvent(
              messageId: messageId,
              contentBlockId: activeTextBlockId!,
              deltaType: StreamingContentDeltaType.text,
              value: text,
            );
          }
          if (thoughtSignature != null) {
            yield StreamingContentBlockDeltaEvent(
              messageId: messageId,
              contentBlockId: activeTextBlockId!,
              deltaType: StreamingContentDeltaType.signature,
              value: thoughtSignature,
            );
          }
        }
      }
    }

    if (closeActiveThinking() case final stop?) yield stop;
    if (closeActiveText() case final stop?) yield stop;
    if (startedMessage && messageId != null) {
      yield StreamingMessageStopEvent(
        messageId: messageId,
        providerMetadata: <String, dynamic>{
          if (lastFinishReason != null) 'finish_reason': lastFinishReason,
          if (lastUsageMetadata != null) 'usage_metadata': lastUsageMetadata,
        },
      );
    }
  }

  static Map<String, String> _effectiveHeaders(
    Map<String, String> specHeaders,
    LLMConfig runtimeConfig,
  ) {
    return <String, String>{
      'Content-Type': 'application/json',
      'x-goog-api-key': runtimeConfig.apiKey,
      ...specHeaders,
    };
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
