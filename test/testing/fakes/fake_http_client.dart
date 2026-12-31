import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

typedef FakeHttpResponseHandler = Future<http.Response> Function(
  http.BaseRequest request,
);
typedef FakeHttpStreamedResponseHandler = Future<http.StreamedResponse>
    Function(http.BaseRequest request);

/// Scriptable, recording [http.BaseClient] for offline HTTP tests.
///
/// Supports either:
/// - FIFO queued responses via [enqueueResponse], [enqueueJson],
///   [enqueueStreamedResponse], and [enqueueError]; or
/// - a custom [handler] (returning [http.Response]) or [streamedHandler]
///   (returning [http.StreamedResponse]).
class FakeHttpClient extends http.BaseClient {
  FakeHttpClient({
    this.handler,
    this.streamedHandler,
    Iterable<http.Response>? responses,
  }) {
    if (responses != null) {
      for (final response in responses) {
        enqueueResponse(response);
      }
    }
  }

  /// Optional custom handler returning an [http.Response].
  FakeHttpResponseHandler? handler;

  /// Optional custom handler returning an [http.StreamedResponse].
  FakeHttpStreamedResponseHandler? streamedHandler;

  final Queue<FakeHttpStreamedResponseHandler> _queue =
      Queue<FakeHttpStreamedResponseHandler>();

  /// Every request received by [send] in call order.
  final List<http.BaseRequest> recordedRequests = <http.BaseRequest>[];

  /// Whether [close] has been invoked.
  bool isClosed = false;

  /// Enqueues an [http.Response] to be returned by the next [send] call.
  void enqueueResponse(http.Response response) {
    _queue.add((_) async => _toStreamedResponse(response));
  }

  /// Enqueues a JSON-encoded response with `content-type: application/json`.
  void enqueueJson(
    Object? body, {
    int statusCode = 200,
    Map<String, String> headers = const <String, String>{},
    String? reasonPhrase,
  }) {
    enqueueResponse(
      http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        statusCode,
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
          ...headers,
        },
        reasonPhrase: reasonPhrase,
      ),
    );
  }

  /// Enqueues a raw [http.StreamedResponse] for SSE / streaming tests.
  void enqueueStreamedResponse(http.StreamedResponse response) {
    _queue.add((_) async => response);
  }

  /// Enqueues an error to throw on the next [send] call.
  void enqueueError(Object error) {
    _queue.add((_) async => throw error);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    recordedRequests.add(request);

    if (_queue.isNotEmpty) {
      return _queue.removeFirst()(request);
    }

    final customStreamed = streamedHandler;
    if (customStreamed != null) {
      return customStreamed(request);
    }

    final custom = handler;
    if (custom != null) {
      final response = await custom(request);
      return _toStreamedResponse(response);
    }

    throw StateError(
      'FakeHttpClient has no queued response or handler for '
      '${request.method} ${request.url}',
    );
  }

  @override
  void close() {
    isClosed = true;
    super.close();
  }

  static http.StreamedResponse _toStreamedResponse(http.Response response) {
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
      request: response.request,
    );
  }
}
