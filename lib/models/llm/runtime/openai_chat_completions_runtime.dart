import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as oai;

import '../../../utils/logger.dart';
import '../api_protocol_resolver.dart';
import '../llm_cache_usage.dart';
import '../llm_config.dart';
import '../llm_usage_extractor.dart';
import '../streaming_message_event.dart';
import 'chat_completions_stream_event_adapter.dart';
import 'protocol_execution_runtime.dart';
import 'protocol_request_spec.dart';
import 'native_json_request.dart';

/// SDK-backed runtime for the Chat Completions protocol.
class OpenAiChatCompletionsRuntime extends ProtocolExecutionRuntime {
  OpenAiChatCompletionsRuntime({
    http.Client? httpClient,
    http.Client Function()? streamClientFactory,
  })  : _httpClient = httpClient,
        _streamClientFactory = streamClientFactory;

  final http.Client? _httpClient;
  final http.Client Function()? _streamClientFactory;
  static const ChatCompletionsStreamEventAdapter _streamEventAdapter =
      ChatCompletionsStreamEventAdapter();

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) async {
    final spec = requestSpec as ChatCompletionsRequestSpec;
    if (spec.additionalFields.isNotEmpty) {
      return executeNativeJsonRequest(
        client: _httpClient,
        config: runtimeConfig,
        style: ApiStyle.chatCompletions,
        payload: spec.payload,
        timeout: timeout,
      );
    }
    final client = _buildClient(runtimeConfig, timeout: timeout);
    try {
      final response = await client.chat.completions.create(spec.request);
      final responseJson = response.toJson();
      final extractedUsage = LlmUsageExtractor.extract(responseJson);
      Logger.trace('OpenAiChatCompletionsRuntime',
          'responseJson.usage: ${responseJson['usage']}');
      Logger.trace(
          'OpenAiChatCompletionsRuntime',
          'extractedUsage: inputTokens=${extractedUsage?.inputTokens}, '
              'cachedInputTokens=${extractedUsage?.cachedInputTokens}');
      return ProtocolExecutionResult(
        rawResponseJson: responseJson,
        cacheUsage: extractedUsage,
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    required Duration overallTimeout,
    Future<void>? abortTrigger,
  }) async {
    final spec = requestSpec as ChatCompletionsRequestSpec;
    final payload = <String, dynamic>{
      ...spec.payload,
      'stream': true,
      if (_requestsStreamUsage(runtimeConfig.apiUrl))
        'stream_options': const {'include_usage': true},
    };
    final client = _httpClient ?? _streamClientFactory?.call() ?? http.Client();
    final owned = _httpClient == null;
    var transferred = false;
    try {
      final streamedResponse = await client
          .send(
            http.AbortableRequest(
              'POST',
              const ApiProtocolResolver().buildRequestUri(
                runtimeConfig.apiUrl,
                ApiStyle.chatCompletions,
              ),
              abortTrigger: abortTrigger,
            )
              ..headers.addAll({
                'Content-Type': 'application/json',
                'Authorization': 'Bearer ${runtimeConfig.apiKey}',
              })
              ..body = jsonEncode(payload),
          )
          .timeout(idleTimeout);

      final contentType = streamedResponse.headers['content-type'] ?? '';
      if (!contentType.toLowerCase().contains('text/event-stream')) {
        final responseText =
            await streamedResponse.stream.bytesToString().timeout(idleTimeout);
        if (responseText.trim().isEmpty) {
          return ProtocolStreamExecutionResult(
            events: const Stream.empty(),
            nonStreamingFallbackJson: <String, dynamic>{},
          );
        }
        final decoded = jsonDecode(responseText);
        final fallbackUsage = decoded is Map<String, dynamic>
            ? LlmUsageExtractor.extract(decoded)
            : null;
        return ProtocolStreamExecutionResult(
          events: const Stream.empty(),
          nonStreamingFallbackJson:
              decoded is Map<String, dynamic> ? decoded : <String, dynamic>{},
          cacheUsage: fallbackUsage,
        );
      }

      LlmCacheUsage? usage;
      ProtocolStreamTermination? termination;
      final events = _createAdaptedEventStream(
        streamedResponse: streamedResponse,
        onUsageExtracted: (value) => usage = value,
        onOutputLength: () =>
            termination = ProtocolStreamTermination.outputLength,
        ownedClient: owned ? client : null,
      ).timeout(idleTimeout);
      transferred = true;
      return ProtocolStreamExecutionResult(
        events: events,
        readStreamUsage: () => usage,
        readStreamTermination: () => termination,
      );
    } finally {
      // Only the SSE path hands the connection to the stream subscription.
      if (!transferred && owned) client.close();
    }
  }

  // Other compatible endpoints can send usage without this option, and may
  // reject the option itself. Only opt in on endpoints that document it.
  bool _requestsStreamUsage(String apiUrl) {
    final endpoint = Uri.tryParse(apiUrl);
    return endpoint?.scheme == 'https' &&
        const {
          'api.openai.com',
          'api.minimax.io',
          'api-us.minimax.io',
          'api.minimax.cn',
          'api.minimaxi.com',
        }.contains(endpoint?.host);
  }

  Stream<StreamingMessageEvent> _createAdaptedEventStream({
    required http.StreamedResponse streamedResponse,
    required void Function(LlmCacheUsage) onUsageExtracted,
    required void Function() onOutputLength,
    required http.Client? ownedClient,
  }) async* {
    String? messageId;
    Map<String, dynamic>? responseMetadata;
    try {
      // Consume each frame as it arrives. Waiting for EOF here would delay
      // preview and make a healthy long generation look idle to the planner.
      final chunks = _decodeChunks(
        streamedResponse.stream,
        onUsageExtracted,
        onOutputLength,
      );
      await for (final event in _streamEventAdapter.adapt(chunks)) {
        messageId ??= event.messageId;
        // A local preview ID is not necessarily a provider response ID.
        responseMetadata ??= event.providerMetadata;
        yield event;
      }
      if (messageId != null) {
        yield StreamingMessageStopEvent(
          messageId: messageId,
          providerMetadata: responseMetadata,
        );
      }
    } finally {
      ownedClient?.close();
    }
  }

  Stream<Map<String, dynamic>> _decodeChunks(
    http.ByteStream bytes,
    void Function(LlmCacheUsage) onUsageExtracted,
    void Function() onOutputLength,
  ) async* {
    await for (final line
        in bytes.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final payload = line.substring(5).trim();
      if (payload == '[DONE]') break;
      if (payload.isEmpty) continue;

      final Object? data;
      try {
        data = jsonDecode(payload);
      } on FormatException {
        Logger.w('OpenAiChatCompletionsRuntime', 'Ignored malformed SSE data');
        continue;
      }
      if (data is! Map<String, dynamic>) continue;
      // A usage-only frame is not an assistant message.
      final usage = LlmUsageExtractor.extract(data);
      if (usage != null) onUsageExtracted(usage);
      final choices = data['choices'];
      if (choices is! List || choices.isEmpty) continue;
      final choice = choices.first;
      if (choice is! Map) continue;
      if (choice['finish_reason'] == 'length') onOutputLength();
      if (choice['delta'] is Map) yield data;
    }
  }

  oai.OpenAIClient _buildClient(
    LLMConfig runtimeConfig, {
    required Duration timeout,
  }) {
    return oai.OpenAIClient(
      config: oai.OpenAIConfig(
        authProvider: oai.ApiKeyProvider(runtimeConfig.apiKey),
        baseUrl: const ApiProtocolResolver().buildSdkBaseUrl(
          runtimeConfig.apiUrl,
          ApiStyle.chatCompletions,
        ),
        timeout: timeout,
      ),
      httpClient: _httpClient,
      streamClientFactory: _streamClientFactory,
    );
  }
}
