import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../llm_network_error.dart';
import 'llm_http_transport.dart';

/// Creates an IO-backed [http.Client] with an explicit TCP/TLS connect timeout.
http.Client createPlatformLlmHttpClient({
  required Duration connectTimeout,
}) {
  final ioClient = HttpClient()..connectionTimeout = connectTimeout;
  return IOClient(ioClient);
}

/// Checks whether the device has at least one active non-loopback interface.
/// Fails open on unsupported environments or query errors so valid requests are
/// never blocked falsely.
Future<void> ensurePlatformNetworkAvailable(Uri uri) async {
  final host = uri.host.trim().toLowerCase();
  if (host.isEmpty ||
      host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      host == '0.0.0.0') {
    return;
  }
  // Android 11+ (API 30+) restricts NETLINK_ROUTE queries in app sandboxes,
  // so NetworkInterface.list() can return empty even when Wi-Fi/cellular is
  // active. Similarly, custom HttpOverrides may tunnel through a local proxy.
  // Fail open here and let the real socket/DNS connect report true offline errors.
  if (Platform.isAndroid || HttpOverrides.current != null) {
    return;
  }
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
    ).timeout(const Duration(milliseconds: 500));
    if (interfaces.isEmpty) {
      throw LlmNetworkException(
        kind: LlmFailureKind.offline,
        phase: LlmRequestPhase.preflight,
        host: uri.host,
        detail: 'no_active_network_interface',
      );
    }
  } on LlmNetworkException {
    rethrow;
  } catch (_) {
    // Fail open if platform policy restricts interface inspection.
  }
}

/// Two-phase IO streaming POST:
/// 1) `openUrl` bounded by [connectTimeout] (DNS + TCP + Proxy CONNECT + TLS)
/// 2) `request.close` bounded by [idleTimeout] (request upload + server TTFB)
Future<http.StreamedResponse> sendPlatformLlmStreamRequest({
  required Uri uri,
  required Map<String, String> headers,
  required String body,
  required Duration connectTimeout,
  required Duration idleTimeout,
  Future<void>? abortTrigger,
}) async {
  await ensurePlatformNetworkAvailable(uri);

  final ioClient = HttpClient()..connectionTimeout = connectTimeout;
  var aborted = false;
  var transferred = false;
  HttpClientRequest? activeRequest;

  if (abortTrigger != null) {
    unawaited(abortTrigger.then((_) {
      aborted = true;
      try {
        activeRequest?.abort();
      } catch (_) {}
      ioClient.close(force: true);
    }));
  }

  try {
    // Phase 1: DNS + TCP + Proxy CONNECT + TLS handshake.
    final HttpClientRequest ioRequest;
    try {
      ioRequest = await _raceAbort(
        ioClient.openUrl('POST', uri).timeout(connectTimeout),
        abortTrigger,
        uri,
      );
    } on http.RequestAbortedException {
      rethrow;
    } catch (error) {
      if (aborted) throw http.RequestAbortedException(uri);
      throw wrapLlmTransportError(
        error,
        phase: LlmRequestPhase.connecting,
        host: uri.host,
        timeoutDuration: connectTimeout,
      );
    }

    if (aborted) {
      ioRequest.abort();
      throw http.RequestAbortedException(uri);
    }

    activeRequest = ioRequest;
    headers.forEach((key, value) {
      ioRequest.headers.set(key, value);
    });
    final bodyBytes = utf8.encode(body);
    ioRequest.contentLength = bodyBytes.length;

    // Phase 2: Upload request body and wait for response headers (TTFB).
    final HttpClientResponse ioResponse;
    try {
      ioRequest.add(bodyBytes);
      ioResponse = await _raceAbort(
        ioRequest.close().timeout(idleTimeout),
        abortTrigger,
        uri,
      );
    } on http.RequestAbortedException {
      try {
        ioRequest.abort();
      } catch (_) {}
      rethrow;
    } catch (error) {
      if (aborted) throw http.RequestAbortedException(uri);
      try {
        ioRequest.abort();
      } catch (_) {}
      throw wrapLlmTransportError(
        error,
        phase: LlmRequestPhase.waitingFirstByte,
        host: uri.host,
        timeoutDuration: idleTimeout,
      );
    }

    if (aborted) {
      throw http.RequestAbortedException(uri);
    }

    final responseHeaders = <String, String>{};
    ioResponse.headers.forEach((name, values) {
      responseHeaders[name.toLowerCase()] = values.join(', ');
    });

    transferred = true;
    return http.StreamedResponse(
      _wrapResponseStream(
        ioResponse: ioResponse,
        ioClient: ioClient,
        uri: uri,
        isAborted: () => aborted,
      ),
      ioResponse.statusCode,
      contentLength:
          ioResponse.contentLength == -1 ? null : ioResponse.contentLength,
      headers: responseHeaders,
      isRedirect: ioResponse.isRedirect,
      persistentConnection: ioResponse.persistentConnection,
      reasonPhrase: ioResponse.reasonPhrase,
    );
  } finally {
    if (!transferred) {
      ioClient.close(force: true);
    }
  }
}

Future<T> _raceAbort<T>(
  Future<T> pending,
  Future<void>? abortTrigger,
  Uri uri,
) {
  if (abortTrigger == null) return pending;
  // Observe late errors on `pending` if `abortTrigger` wins the race.
  pending.ignore();
  return Future.any<T>([
    pending,
    abortTrigger.then<T>((_) => throw http.RequestAbortedException(uri)),
  ]);
}

Stream<List<int>> _wrapResponseStream({
  required HttpClientResponse ioResponse,
  required HttpClient ioClient,
  required Uri uri,
  required bool Function() isAborted,
}) async* {
  var failedOrAborted = false;
  try {
    await for (final chunk in ioResponse) {
      if (isAborted()) {
        failedOrAborted = true;
        throw http.RequestAbortedException(uri);
      }
      yield chunk;
    }
  } catch (error) {
    failedOrAborted = true;
    if (isAborted()) {
      throw http.RequestAbortedException(uri);
    }
    throw wrapLlmTransportError(
      error,
      phase: LlmRequestPhase.streaming,
      host: uri.host,
    );
  } finally {
    ioClient.close(force: failedOrAborted || isAborted());
  }
}
