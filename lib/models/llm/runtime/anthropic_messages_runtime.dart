import 'dart:async';
import 'dart:convert';

import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart' as anthropic;
import 'package:http/http.dart' as http;

import '../../../utils/logger.dart';
import '../api_protocol_resolver.dart';
import '../llm_cache_usage.dart';
import '../llm_config.dart';
import '../llm_usage_extractor.dart';
import 'anthropic_stream_event_adapter.dart';
import 'llm_http_transport.dart';
import 'protocol_execution_runtime.dart';
import 'protocol_request_spec.dart';

typedef AnthropicStreamRequestExecutor =
    Stream<anthropic.MessageStreamEvent> Function({
      required anthropic.MessageCreateRequest request,
      required http.StreamedResponse streamedResponse,
    });

/// SDK-backed runtime for the Anthropic Messages protocol.
class AnthropicMessagesRuntime extends ProtocolExecutionRuntime {
  AnthropicMessagesRuntime({
    http.Client? httpClient,
    AnthropicStreamEventAdapter? streamEventAdapter,
    AnthropicStreamRequestExecutor? streamRequestExecutor,
    Duration connectTimeout = kDefaultLlmConnectTimeout,
  })  : _httpClient = httpClient,
        _streamEventAdapter = streamEventAdapter ?? const AnthropicStreamEventAdapter(),
        _streamRequestExecutor = streamRequestExecutor,
        _connectTimeout = connectTimeout;

  final http.Client? _httpClient;
  final AnthropicStreamEventAdapter _streamEventAdapter;
  final AnthropicStreamRequestExecutor? _streamRequestExecutor;
  final Duration _connectTimeout;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) async {
    final spec = requestSpec as AnthropicMessagesRequestSpec;
    if (_httpClient == null) {
      await ensureLlmNetworkAvailableIfSupported(
        const ApiProtocolResolver().buildRequestUri(
          runtimeConfig.apiUrl,
          ApiStyle.anthropicMessages,
        ),
      );
    }
    final ownedClient = _httpClient == null
        ? createLlmHttpClient(connectTimeout: _connectTimeout)
        : null;
    final client = _buildClient(
      runtimeConfig,
      timeout: timeout,
      httpClient: _httpClient ?? ownedClient,
    );
    try {
      final response = await client.messages.create(spec.request);
      final responseJson = response.toJson();
      final extractedUsage = LlmUsageExtractor.extract(responseJson);
      Logger.trace('AnthropicMessagesRuntime', 'responseJson.usage: ${responseJson['usage']}');
      Logger.trace('AnthropicMessagesRuntime', 'extractedUsage: inputTokens=${extractedUsage?.inputTokens}, '
          'cacheRead=${extractedUsage?.cacheReadInputTokens}, '
          'cacheWrite=${extractedUsage?.cacheWriteInputTokens}');
      return ProtocolExecutionResult(
        rawResponseJson: responseJson,
        cacheUsage: extractedUsage,
      );
    } finally {
      client.close();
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
    final spec = requestSpec as AnthropicMessagesRequestSpec;
    final payload = <String, dynamic>{
      ...spec.request.toJson(),
      'stream': true,
    };
    final headers = {
      'Content-Type': 'application/json',
      'x-api-key': runtimeConfig.apiKey,
      'anthropic-version': '2023-06-01',
    };
    final uri = const ApiProtocolResolver().buildRequestUri(
      runtimeConfig.apiUrl,
      ApiStyle.anthropicMessages,
    );
    final streamedResponse = await sendLlmStreamRequest(
      uri: uri,
      headers: headers,
      body: jsonEncode(payload),
      idleTimeout: idleTimeout,
      connectTimeout: _connectTimeout,
      injectedClient: _httpClient,
      abortTrigger: abortTrigger,
    );

    final contentType = streamedResponse.headers['content-type'] ?? '';
    if (!contentType.toLowerCase().contains('text/event-stream')) {
      final responseText =
          await streamedResponse.stream.bytesToString().timeout(idleTimeout);
      final fallbackJson = decodeNonSseFallbackPayload(
        responseText: responseText,
        statusCode: streamedResponse.statusCode,
        reasonPhrase: streamedResponse.reasonPhrase,
        retryAfterHeader: streamedResponse.headers['retry-after'],
        host: uri.host,
      );
      return ProtocolStreamExecutionResult(
        events: const Stream.empty(),
        nonStreamingFallbackJson: fallbackJson,
        cacheUsage: LlmUsageExtractor.extract(fallbackJson),
      );
    }

    LlmCacheUsage? collectedUsage;
    ProtocolStreamTermination? termination;
    final eventStream = (_streamRequestExecutor ?? _createSdkStream)(
      request: spec.request,
      streamedResponse: streamedResponse,
    );

    return ProtocolStreamExecutionResult(
      events: _streamEventAdapter.adaptPreview(
        eventStream,
        onUsageExtracted: (usage) => collectedUsage = usage,
        onOutputLength: () =>
            termination = ProtocolStreamTermination.outputLength,
      ),
      readStreamUsage: () => collectedUsage,
      readStreamTermination: () => termination,
    );
  }

  Stream<anthropic.MessageStreamEvent> _createSdkStream({
    required anthropic.MessageCreateRequest request,
    required http.StreamedResponse streamedResponse,
  }) async* {
    final parser = anthropic.SseParser();
    var fallbackIndex = 0;
    await for (final rawEvent in parser.parse(streamedResponse.stream)) {
      yield anthropic.MessageStreamEvent.fromJson(
        _normalizeStreamingEventJson(
          rawEvent,
          fallbackIndex: fallbackIndex,
        ),
      );
      final eventIndex = rawEvent['index'];
      if (eventIndex is int) {
        fallbackIndex = eventIndex;
      }
    }
  }

  Map<String, dynamic> _normalizeStreamingEventJson(
    Map<String, dynamic> rawEvent, {
    required int fallbackIndex,
  }) {
    final normalized = Map<String, dynamic>.from(rawEvent)..remove('_event');
    final type = normalized['type'];
    if (type == 'content_block_start' ||
        type == 'content_block_delta' ||
        type == 'content_block_stop') {
      normalized['index'] = normalized['index'] is int
          ? normalized['index']
          : fallbackIndex;
    }
    if (type == 'content_block_start') {
      final contentBlock = normalized['content_block'];
      if (contentBlock is Map) {
        final normalizedBlock = Map<String, dynamic>.from(contentBlock);
        if (normalizedBlock['type'] == 'tool_use' &&
            normalizedBlock['input'] == null) {
          normalizedBlock['input'] = const <String, dynamic>{};
        }
        if (normalizedBlock['type'] == 'thinking' &&
            normalizedBlock['signature'] == null) {
          normalizedBlock['signature'] = '';
        }
        normalized['content_block'] = normalizedBlock;
      }
    }
    return normalized;
  }

  anthropic.AnthropicClient _buildClient(
    LLMConfig runtimeConfig, {
    required Duration timeout,
    http.Client? httpClient,
  }) {
    return anthropic.AnthropicClient(
      config: anthropic.AnthropicConfig(
        authProvider: anthropic.ApiKeyProvider(runtimeConfig.apiKey),
        baseUrl: const ApiProtocolResolver().buildSdkBaseUrl(
          runtimeConfig.apiUrl,
          ApiStyle.anthropicMessages,
        ),
        timeout: timeout,
      ),
      httpClient: httpClient,
    );
  }
}
