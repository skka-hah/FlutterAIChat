import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_protocol_resolver.dart';
import '../llm_config.dart';
import '../llm_network_error.dart';
import '../llm_usage_extractor.dart';
import 'llm_http_transport.dart';
import 'protocol_execution_runtime.dart';

/// Sends native fields that the installed SDK cannot serialize yet.
Future<ProtocolExecutionResult> executeNativeJsonRequest({
  required http.Client? client,
  required LLMConfig config,
  required ApiStyle style,
  required Map<String, dynamic> payload,
  required Duration timeout,
  Duration connectTimeout = kDefaultLlmConnectTimeout,
}) async {
  final uri = const ApiProtocolResolver().buildRequestUri(config.apiUrl, style);
  if (client == null) {
    await ensureLlmNetworkAvailableIfSupported(uri);
  }
  final transport = client ?? createLlmHttpClient(connectTimeout: connectTimeout);
  try {
    final http.Response response;
    try {
      response = await transport
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${config.apiKey}',
            },
            body: jsonEncode(payload),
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
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid model response');
    }
    return ProtocolExecutionResult(
      rawResponseJson: decoded,
      cacheUsage: LlmUsageExtractor.extract(decoded),
    );
  } finally {
    if (client == null) transport.close();
  }
}
