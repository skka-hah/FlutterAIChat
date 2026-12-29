import 'dart:convert';

import 'package:http/http.dart' as http;

/// A permanent event rejection can be isolated. Other failures keep the batch.
enum IngestResult { accepted, rejected, unauthorized, retry }

/// Posts only to the dataset provisioned for personal diagnostics.
class AxiomIngest {
  AxiomIngest(String token, {http.Client Function()? createClient})
      : _token = token,
        _createClient = createClient ?? http.Client.new;

  static final _endpoint =
      Uri.https('us-east-1.aws.edge.axiom.co', '/v1/ingest/flutter-ai-chat');
  final String _token;
  final http.Client Function() _createClient;
  http.Client? _active;

  /// Cancel in-flight transport on opt-out. Previously accepted events remain.
  void cancel() => _active?.close();

  /// Never echo server bodies, credential values or request payloads on failure.
  Future<IngestResult> send(List<String> events) async {
    final client = _active = _createClient();
    try {
      final request = http.Request('POST', _endpoint)
        ..followRedirects = false
        ..headers.addAll({
          'Authorization': 'Bearer $_token',
          'Content-Type': 'application/json',
        })
        ..bodyBytes = utf8.encode('[${events.join(',')}]');
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 15));
      final code = response.statusCode;
      if (code == 401 || code == 403) return IngestResult.unauthorized;
      // A request-level bad request can be a service configuration problem.
      // Only isolate explicit per-event failures or a payload size rejection.
      if (code == 413) return IngestResult.rejected;
      if (code < 200 || code >= 300) return IngestResult.retry;
      final body = jsonDecode(response.body);
      if (body is! Map) return IngestResult.retry;
      final failed = body['failed'];
      if (failed is int && failed > 0) {
        return IngestResult.rejected;
      }
      if (body['ingested'] != events.length || body['failed'] != 0) {
        return IngestResult.retry;
      }
      return IngestResult.accepted;
    } catch (_) {
      return IngestResult.retry;
    } finally {
      if (identical(_active, client)) _active = null;
      client.close();
    }
  }
}
