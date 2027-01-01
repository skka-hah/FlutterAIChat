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
import 'responses_stream_event_adapter.dart';
import 'llm_http_transport.dart';
import 'protocol_execution_runtime.dart';
import 'protocol_request_spec.dart';
import 'native_json_request.dart';

typedef OpenAiResponsesStreamRequestExecutor = Stream<oai.ResponseStreamEvent>
    Function({
  required oai.CreateResponseRequest request,
  required http.StreamedResponse streamedResponse,
});

/// SDK-backed runtime for the OpenAI Responses protocol.
class OpenAiResponsesRuntime extends ProtocolExecutionRuntime {
  static const int _streamEventPreviewMaxChars = 4000;

  OpenAiResponsesRuntime({
    http.Client? httpClient,
    http.Client Function()? streamClientFactory,
    ResponsesStreamEventAdapter? streamEventAdapter,
    OpenAiResponsesStreamRequestExecutor? streamRequestExecutor,
    Duration connectTimeout = kDefaultLlmConnectTimeout,
  })  : _httpClient = httpClient,
        _streamClientFactory = streamClientFactory,
        _streamEventAdapter =
            streamEventAdapter ?? const ResponsesStreamEventAdapter(),
        _streamRequestExecutor = streamRequestExecutor,
        _connectTimeout = connectTimeout;

  final http.Client? _httpClient;
  final http.Client Function()? _streamClientFactory;
  final ResponsesStreamEventAdapter _streamEventAdapter;
  final OpenAiResponsesStreamRequestExecutor? _streamRequestExecutor;
  final Duration _connectTimeout;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) async {
    final spec = requestSpec as ResponsesRequestSpec;
    if (spec.additionalFields.isNotEmpty) {
      return executeNativeJsonRequest(
        client: _httpClient,
        config: runtimeConfig,
        style: ApiStyle.responses,
        payload: spec.payload,
        timeout: timeout,
        connectTimeout: _connectTimeout,
      );
    }
    if (_httpClient == null) {
      await ensureLlmNetworkAvailableIfSupported(
        const ApiProtocolResolver().buildRequestUri(
          runtimeConfig.apiUrl,
          ApiStyle.responses,
        ),
      );
    }
    final client = _buildClient(runtimeConfig, timeout: timeout);
    try {
      final response = await client.responses.create(spec.request);
      final responseJson = response.toJson();
      final extractedUsage = LlmUsageExtractor.extract(responseJson);
      Logger.trace(
        'OpenAiResponsesRuntime',
        'responseJson.usage: ${responseJson['usage']}',
      );
      Logger.trace(
        'OpenAiResponsesRuntime',
        'extractedUsage: inputTokens=${extractedUsage?.inputTokens}, '
            'cachedInputTokens=${extractedUsage?.cachedInputTokens}',
      );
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
    Future<void>? abortTrigger,
  }) async {
    final spec = requestSpec as ResponsesRequestSpec;
    final payload = spec.payload;
    final uri = const ApiProtocolResolver().buildRequestUri(
      runtimeConfig.apiUrl,
      ApiStyle.responses,
    );
    final streamedResponse = await sendLlmStreamRequest(
      uri: uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${runtimeConfig.apiKey}',
      },
      body: jsonEncode({
        ...payload,
        'stream': true,
      }),
      idleTimeout: idleTimeout,
      connectTimeout: _connectTimeout,
      injectedClient: _httpClient,
      streamClientFactory: _streamClientFactory,
      abortTrigger: abortTrigger,
    );

    final contentType = streamedResponse.headers['content-type'] ?? '';
    if (!contentType.toLowerCase().contains('text/event-stream')) {
      final responseText =
          await streamedResponse.stream.bytesToString().timeout(idleTimeout);
      final statusCode = streamedResponse.statusCode;
      final reasonPhrase = streamedResponse.reasonPhrase;
      if (responseText.trim().isEmpty) {
        Logger.w(
          'OpenAiResponsesRuntime',
          'responses stream returned non-SSE empty body '
              'status=$statusCode reason=${reasonPhrase ?? ''}',
        );
      } else if (statusCode < 200 || statusCode >= 300) {
        Logger.w(
          'OpenAiResponsesRuntime',
          'responses stream returned non-SSE error '
              'status=$statusCode reason=${reasonPhrase ?? ''} body=$responseText',
        );
      }
      final fallbackJson = decodeNonSseFallbackPayload(
        responseText: responseText,
        statusCode: statusCode,
        reasonPhrase: reasonPhrase,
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
      events: _streamRequestExecutor == null
          ? _createAdaptedEventStream(
              streamedResponse: streamedResponse,
              host: uri.host,
              onUsageExtracted: (usage) => collectedUsage = usage,
              onOutputLength: () =>
                  termination = ProtocolStreamTermination.outputLength,
            )
          : _streamEventAdapter.adaptPreview(
              _streamRequestExecutor!(
                request: spec.request,
                streamedResponse: streamedResponse,
              ),
              host: uri.host,
            ),
      readStreamUsage: () => collectedUsage,
      readStreamTermination: () => termination,
    );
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
          ApiStyle.responses,
        ),
        timeout: timeout,
      ),
      httpClient: _SdkCompatibleResponsesHttpClient(
        inner: _httpClient ??
            createLlmHttpClient(connectTimeout: _connectTimeout),
        ownsInner: _httpClient == null,
      ),
      streamClientFactory: _streamClientFactory,
    );
  }

  Stream<StreamingMessageEvent> _createAdaptedEventStream({
    required http.StreamedResponse streamedResponse,
    required String? host,
    required void Function(LlmCacheUsage) onUsageExtracted,
    required void Function() onOutputLength,
  }) async* {
    // Stream and adapt each SSE frame incrementally as it arrives. Buffering
    // until EOF starves live UI preview and causes healthy long generations
    // (e.g. >60s complex app authoring) to falsely hit idle timeout.
    String? latestResponseId;
    var emittedResponseId = false;
    final typedEvents = _parseNormalizedResponseEvents(
      streamedResponse: streamedResponse,
      host: host,
      onUsageExtracted: onUsageExtracted,
      onOutputLength: onOutputLength,
      onResponseId: (id) => latestResponseId ??= id,
    );
    await for (final event
        in _streamEventAdapter.adaptPreview(typedEvents, host: host)) {
      if (!emittedResponseId && latestResponseId != null) {
        emittedResponseId = true;
        yield StreamingMessageStartEvent(
          messageId: latestResponseId!,
          providerMetadata: {'response_id': latestResponseId!},
        );
      }
      yield event;
    }
    if (!emittedResponseId && latestResponseId != null) {
      yield StreamingMessageStartEvent(
        messageId: latestResponseId!,
        providerMetadata: {'response_id': latestResponseId!},
      );
    }
  }

  Stream<oai.ResponseStreamEvent> _parseNormalizedResponseEvents({
    required http.StreamedResponse streamedResponse,
    required String? host,
    required void Function(LlmCacheUsage) onUsageExtracted,
    required void Function() onOutputLength,
    required void Function(String) onResponseId,
  }) async* {
    const parser = oai.SseParser();
    var fallbackOutputIndex = 0;
    final latestToolArgumentsByOutputIndex = <int, String>{};
    String? responseId;
    var hasReceivedContent = false;

    await for (final rawEvent in parser.parse(streamedResponse.stream)) {
      final discoveredId = _extractResponseId(rawEvent);
      if (responseId == null && discoveredId != null) {
        responseId = discoveredId;
        onResponseId(discoveredId);
      }
      final type = rawEvent['type'];
      if (type == 'response.output_text.delta' ||
          type == 'response.reasoning.delta' ||
          type == 'response.reasoning_summary_text.delta' ||
          type == 'response.function_call_arguments.delta' ||
          type == 'response.output_item.added') {
        hasReceivedContent = true;
      }
      final response = rawEvent['response'];
      if ((type == 'response.completed' ||
              type == 'response.done' ||
              type == 'response.incomplete') &&
          response is Map<String, dynamic>) {
        final usage = LlmUsageExtractor.extract(response);
        if (usage != null) {
          onUsageExtracted(usage);
          Logger.trace(
              'OpenAiResponsesRuntime',
              'stream usage extracted: inputTokens=${usage.inputTokens}, '
                  'cachedInputTokens=${usage.cachedInputTokens}');
        }
        final incompleteDetails = response['incomplete_details'];
        final incompleteReason = incompleteDetails is Map
            ? incompleteDetails['reason']?.toString()
            : null;
        if (incompleteReason == 'max_output_tokens') {
          onOutputLength();
        }
      }

      final normalizedJson = _normalizeStreamingEventJson(
        rawEvent,
        fallbackOutputIndex: fallbackOutputIndex,
        latestToolArgumentsByOutputIndex: latestToolArgumentsByOutputIndex,
      );
      if (responseId != null &&
          normalizedJson['response_id'] == null &&
          normalizedJson['response'] == null) {
        normalizedJson['response_id'] = responseId;
      }
      final oai.ResponseStreamEvent typedEvent;
      try {
        typedEvent = oai.ResponseStreamEvent.fromJson(normalizedJson);
      } catch (error) {
        if (type == 'response.failed') {
          throw ResponsesStreamEventAdapter.buildResponseFailedException(
            rawEvent,
            host: host,
            hasReceivedContent: hasReceivedContent,
          );
        }
        Logger.e(
          'OpenAiResponsesRuntime',
          'responses.stream.typed_event_parse_failed '
              'type=${type ?? 'unknown'} '
              'rawEvent=${_previewJson(rawEvent)} '
              'normalizedEvent=${_previewJson(normalizedJson)}',
          error,
        );
        rethrow;
      }

      final rawOutputIndex = rawEvent['output_index'];
      if (rawOutputIndex is int) {
        fallbackOutputIndex = rawOutputIndex;
      }
      if (type == 'response.function_call_arguments.delta') {
        final normalizedIndex =
            rawOutputIndex is int ? rawOutputIndex : fallbackOutputIndex;
        final delta = rawEvent['delta'];
        if (delta is String && delta.isNotEmpty) {
          latestToolArgumentsByOutputIndex.update(
            normalizedIndex,
            (existing) => existing + delta,
            ifAbsent: () => delta,
          );
        }
      }

      yield typedEvent;
    }
  }

  Map<String, dynamic> _normalizeStreamingEventJson(
    Map<String, dynamic> rawEvent, {
    required int fallbackOutputIndex,
    required Map<int, String> latestToolArgumentsByOutputIndex,
  }) {
    final normalized = Map<String, dynamic>.from(rawEvent)..remove('_event');
    final type = normalized['type'];

    if (_shouldNormalizeResponsePayload(type, normalized['response'])) {
      final response = normalized['response'];
      if (response is Map<String, dynamic>) {
        normalized['response'] =
            _SdkCompatibleResponsesNormalizer.normalizeResponseJsonForSdk(
          response,
        );
      }
    }

    if (_requiresOutputIndex(type)) {
      normalized['output_index'] = normalized['output_index'] is int
          ? normalized['output_index']
          : fallbackOutputIndex;
    }

    if (type == 'response.output_text.delta') {
      normalized['content_index'] =
          normalized['content_index'] is int ? normalized['content_index'] : 0;
    }

    if (type == 'response.output_item.added') {
      final item = normalized['item'];
      if (item is Map<String, dynamic>) {
        normalized['item'] =
            _SdkCompatibleResponsesNormalizer.normalizeOutputItemJsonForSdk(
          item,
        );
      }
      final normalizedItem = normalized['item'];
      if (normalizedItem is Map<String, dynamic> &&
          normalizedItem['type'] == 'function_call') {
        final outputIndex =
            normalized['output_index'] as int? ?? fallbackOutputIndex;
        normalized['item'] = <String, dynamic>{
          'id': normalizedItem['id'] ?? 'fc_$outputIndex',
          'call_id': normalizedItem['call_id'] ??
              normalizedItem['id'] ??
              'fc_$outputIndex',
          'name': normalizedItem['name'] ?? '',
          'arguments': normalizedItem['arguments'] ?? '',
          ...normalizedItem,
        };
      }
    }

    if (type == 'response.output_item.done') {
      final item = normalized['item'];
      if (item is Map<String, dynamic>) {
        normalized['item'] =
            _SdkCompatibleResponsesNormalizer.normalizeOutputItemJsonForSdk(
          item,
        );
      }
    }

    if (type == 'response.content_part.added' ||
        type == 'response.content_part.done') {
      final part = normalized['part'];
      if (part is Map<String, dynamic>) {
        normalized['part'] =
            _SdkCompatibleResponsesNormalizer.normalizeMessageContentJsonForSdk(
          part,
        );
      }
    }

    if (type == 'response.function_call_arguments.done') {
      final outputIndex =
          normalized['output_index'] as int? ?? fallbackOutputIndex;
      normalized['arguments'] = normalized['arguments'] ??
          latestToolArgumentsByOutputIndex[outputIndex] ??
          '';
    }

    return normalized;
  }

  bool _requiresOutputIndex(dynamic type) {
    return type == 'response.output_item.added' ||
        type == 'response.output_item.done' ||
        type == 'response.output_text.delta' ||
        type == 'response.output_text.done' ||
        type == 'response.function_call_arguments.delta' ||
        type == 'response.function_call_arguments.done';
  }

  bool _shouldNormalizeResponsePayload(dynamic type, dynamic response) {
    return type is String &&
        type.startsWith('response.') &&
        response is Map<String, dynamic>;
  }

  String? _extractResponseId(Map<String, dynamic> rawEvent) {
    final response = rawEvent['response'];
    if (response is Map<String, dynamic>) {
      final id = response['id'];
      if (id is String && id.trim().isNotEmpty) {
        return id;
      }
    }
    final responseId = rawEvent['response_id'];
    if (responseId is String && responseId.trim().isNotEmpty) {
      return responseId;
    }
    return null;
  }

  String _previewJson(Map<String, dynamic> value) {
    final encoded = jsonEncode(value);
    if (encoded.length <= _streamEventPreviewMaxChars) {
      return encoded;
    }
    return '${encoded.substring(0, _streamEventPreviewMaxChars - 3)}...';
  }
}

class _SdkCompatibleResponsesHttpClient extends http.BaseClient {
  _SdkCompatibleResponsesHttpClient({
    required this.inner,
    required this.ownsInner,
  });

  final http.Client inner;
  final bool ownsInner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await inner.send(request);
    if (!_shouldNormalize(request, response)) {
      return response;
    }

    final bodyBytes = await response.stream.toBytes();
    final normalizedBytes = _normalizeBodyBytes(bodyBytes);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([normalizedBytes]),
      response.statusCode,
      contentLength: normalizedBytes.length,
      request: request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() {
    if (ownsInner) {
      inner.close();
    }
  }

  bool _shouldNormalize(
    http.BaseRequest request,
    http.StreamedResponse response,
  ) {
    if (request.method.toUpperCase() != 'POST') {
      return false;
    }
    final contentType = response.headers['content-type'] ?? '';
    if (!contentType.toLowerCase().contains('application/json')) {
      return false;
    }
    return request.url.path.endsWith('/responses');
  }

  List<int> _normalizeBodyBytes(List<int> bodyBytes) {
    final decoded = jsonDecode(utf8.decode(bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      return bodyBytes;
    }
    final normalized =
        _SdkCompatibleResponsesNormalizer.normalizeResponseJsonForSdk(decoded);
    return utf8.encode(jsonEncode(normalized));
  }
}

class _SdkCompatibleResponsesNormalizer {
  static Map<String, dynamic> normalizeResponseJsonForSdk(
    Map<String, dynamic> json,
  ) {
    final normalized = Map<String, dynamic>.from(json);
    normalized['object'] = normalized['object'] ?? 'response';
    normalized['created_at'] = _coerceCreatedAt(normalized['created_at']);
    normalized['status'] = _normalizeResponseStatus(normalized['status']);

    final rawOutput = normalized['output'];
    if (rawOutput is List) {
      normalized['output'] = rawOutput
          .map((item) => normalizeOutputItemJsonForSdk(item))
          .toList(growable: false);
    } else {
      normalized['output'] = const <Map<String, dynamic>>[];
    }
    return normalized;
  }

  static Map<String, dynamic> normalizeOutputItemJsonForSdk(dynamic rawItem) {
    if (rawItem is! Map) {
      return const <String, dynamic>{'type': 'unknown'};
    }
    final item = Map<String, dynamic>.from(rawItem);
    if (item['type'] == 'message') {
      item['id'] = _nonEmptyString(item['id']) ?? _syntheticMessageId(item);
      item['role'] = _nonEmptyString(item['role']) ?? 'assistant';
      item['status'] = _nonEmptyString(item['status']) ?? 'completed';
      final rawContent = item['content'];
      if (rawContent is List) {
        item['content'] = rawContent
            .map((entry) => normalizeMessageContentJsonForSdk(entry))
            .toList(growable: false);
      } else {
        item['content'] = const <Map<String, dynamic>>[];
      }
    }
    if (item['type'] == 'function_call') {
      final callId =
          _nonEmptyString(item['call_id']) ?? _nonEmptyString(item['id']);
      final syntheticId = callId == null ? 'fc_0' : 'fc_$callId';
      item['id'] = _nonEmptyString(item['id']) ?? syntheticId;
      item['call_id'] = callId ?? item['id'];
      item['name'] = _nonEmptyString(item['name']) ?? '';
      if (item['arguments'] is! String) {
        item['arguments'] = '';
      }
      item['status'] = _nonEmptyString(item['status']) ?? 'completed';
    }
    if (item['type'] == 'reasoning') {
      item['id'] = _nonEmptyString(item['id']) ?? 'reasoning_0';
      final rawSummary = item['summary'];
      if (rawSummary is List) {
        item['summary'] = rawSummary
            .map((entry) => _normalizeReasoningSummary(entry))
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
      } else {
        item['summary'] = const <Map<String, dynamic>>[];
      }
    }
    if (item['type'] == 'web_search_call' ||
        item['type'] == 'file_search_call' ||
        item['type'] == 'code_interpreter_call' ||
        item['type'] == 'image_generation_call' ||
        item['type'] == 'local_shell_call' ||
        item['type'] == 'shell_call' ||
        item['type'] == 'mcp_call' ||
        item['type'] == 'tool_search_call' ||
        item['type'] == 'computer_call' ||
        item['type'] == 'custom_tool_call') {
      item['id'] = _nonEmptyString(item['id']) ?? _syntheticItemId(item);
    }
    if (item['type'] == 'local_shell_call' || item['type'] == 'shell_call') {
      item['status'] = _nonEmptyString(item['status']) ?? 'completed';
    }
    return item;
  }

  static Map<String, dynamic> normalizeMessageContentJsonForSdk(
    dynamic rawEntry,
  ) {
    if (rawEntry is! Map) {
      return const <String, dynamic>{
        'type': 'output_text',
        'text': '',
      };
    }
    final entry = Map<String, dynamic>.from(rawEntry);
    final type = _nonEmptyString(entry['type']) ?? 'output_text';
    entry['type'] = type;
    if ((type == 'output_text' ||
            type == 'reasoning_text' ||
            type == 'summary_text' ||
            type == 'input_text') &&
        entry['text'] is! String) {
      entry['text'] = '';
    }
    if (type == 'refusal' && entry['refusal'] is! String) {
      entry['refusal'] = '';
    }
    if (type == 'output_text' && entry['annotations'] is List) {
      entry['annotations'] = (entry['annotations'] as List)
          .map((annotation) => _normalizeAnnotation(annotation))
          .whereType<Map<String, dynamic>>()
          .toList(growable: false);
    }
    return entry;
  }

  static Map<String, dynamic> _normalizeReasoningSummary(dynamic rawEntry) {
    if (rawEntry is! Map) {
      return const <String, dynamic>{'text': ''};
    }
    final entry = Map<String, dynamic>.from(rawEntry);
    if (entry['text'] is! String) {
      entry['text'] = '';
    }
    return entry;
  }

  static Map<String, dynamic> _normalizeAnnotation(dynamic rawEntry) {
    if (rawEntry is! Map) {
      return const <String, dynamic>{
        'type': 'url_citation',
        'start_index': 0,
        'end_index': 0,
        'url': '',
        'title': ''
      };
    }
    final entry = Map<String, dynamic>.from(rawEntry);
    final type = _nonEmptyString(entry['type']) ?? 'url_citation';
    entry['type'] = type;
    if ((type == 'url_citation' ||
            type == 'file_citation' ||
            type == 'container_file_citation' ||
            type == 'file_path') &&
        entry['start_index'] is! int) {
      entry['start_index'] = 0;
    }
    if ((type == 'url_citation' ||
            type == 'file_citation' ||
            type == 'container_file_citation' ||
            type == 'file_path') &&
        entry['end_index'] is! int) {
      entry['end_index'] = 0;
    }
    if (type == 'url_citation') {
      if (entry['url'] is! String) entry['url'] = '';
      if (entry['title'] is! String) entry['title'] = '';
    }
    if (type == 'file_citation') {
      if (entry['file_id'] is! String) entry['file_id'] = '';
      if (entry['filename'] is! String) entry['filename'] = '';
    }
    if (type == 'container_file_citation') {
      if (entry['container_id'] is! String) entry['container_id'] = '';
      if (entry['file_id'] is! String) entry['file_id'] = '';
      if (entry['filename'] is! String) entry['filename'] = '';
    }
    if (type == 'file_path' && entry['file_path'] is! String) {
      entry['file_path'] = '';
    }
    return entry;
  }

  static int _coerceCreatedAt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      final parsed = int.tryParse(value);
      if (parsed != null) {
        return parsed;
      }
    }
    return 0;
  }

  static String _normalizeResponseStatus(dynamic value) {
    return _nonEmptyString(value) ?? 'completed';
  }

  static String? _nonEmptyString(dynamic value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String _syntheticItemId(Map<String, dynamic> item) {
    final type = _nonEmptyString(item['type']) ?? 'item';
    final hash = item.hashCode.toUnsigned(20).toRadixString(16);
    return '${type}_$hash';
  }

  static String _syntheticMessageId(Map<String, dynamic> item) {
    final textHash = item['content'].hashCode.toUnsigned(20).toRadixString(16);
    return 'msg_$textHash';
  }
}
