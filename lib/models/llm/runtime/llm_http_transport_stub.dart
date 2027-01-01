import 'dart:async';

import 'package:http/http.dart' as http;

import '../llm_network_error.dart';
import 'llm_http_transport.dart';

http.Client createPlatformLlmHttpClient({
  required Duration connectTimeout,
}) {
  return http.Client();
}

Future<void> ensurePlatformNetworkAvailable(Uri uri) async {}

Future<http.StreamedResponse> sendPlatformLlmStreamRequest({
  required Uri uri,
  required Map<String, String> headers,
  required String body,
  required Duration connectTimeout,
  required Duration idleTimeout,
  Future<void>? abortTrigger,
}) async {
  final client = http.Client();
  var transferred = false;
  try {
    final response = await client
        .send(
          http.AbortableRequest(
            'POST',
            uri,
            abortTrigger: abortTrigger,
          )
            ..headers.addAll(headers)
            ..body = body,
        )
        .timeout(idleTimeout);
    transferred = true;
    return http.StreamedResponse(
      _closeWhenDone(response.stream, client),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  } on http.RequestAbortedException {
    rethrow;
  } catch (error) {
    throw wrapLlmTransportError(
      error,
      phase: LlmRequestPhase.waitingFirstByte,
      host: uri.host,
      timeoutDuration: idleTimeout,
    );
  } finally {
    if (!transferred) {
      client.close();
    }
  }
}

Stream<List<int>> _closeWhenDone(
  Stream<List<int>> source,
  http.Client client,
) async* {
  try {
    await for (final chunk in source) {
      yield chunk;
    }
  } finally {
    client.close();
  }
}
