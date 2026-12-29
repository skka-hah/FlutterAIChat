import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_protocol_resolver.dart';
import '../llm_config.dart';
import '../llm_usage_extractor.dart';
import 'protocol_execution_runtime.dart';

/// Sends native fields that the installed SDK cannot serialize yet.
Future<ProtocolExecutionResult> executeNativeJsonRequest({
  required http.Client? client,
  required LLMConfig config,
  required ApiStyle style,
  required Map<String, dynamic> payload,
  required Duration timeout,
}) async {
  final transport = client ?? http.Client();
  try {
    final response = await transport
        .post(
          const ApiProtocolResolver().buildRequestUri(config.apiUrl, style),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${config.apiKey}',
          },
          body: jsonEncode(payload),
        )
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw http.ClientException(
          'Model request failed (HTTP ${response.statusCode})');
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
