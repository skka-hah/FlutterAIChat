import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../llm_network_error.dart';
import 'llm_http_transport_stub.dart'
    if (dart.library.io) 'llm_http_transport_io.dart' as platform_transport;

/// Maximum time allowed to establish DNS + TCP + Proxy CONNECT + TLS handshake
/// before failing fast as a connectivity error.
const Duration kDefaultLlmConnectTimeout = Duration(seconds: 12);

/// Creates an [http.Client] configured with [connectTimeout] on IO platforms.
http.Client createLlmHttpClient({
  Duration connectTimeout = kDefaultLlmConnectTimeout,
}) {
  return platform_transport.createPlatformLlmHttpClient(
    connectTimeout: connectTimeout,
  );
}

/// Fast-fails on IO platforms when the host device reports zero active
/// non-loopback network interfaces (e.g. Airplane mode or all radios disabled).
Future<void> ensureLlmNetworkAvailableIfSupported(Uri uri) {
  return platform_transport.ensurePlatformNetworkAvailable(uri);
}

/// Sends a streaming POST request with explicit connect vs. first-byte phases.
///
/// When [injectedClient] or [streamClientFactory] is provided (for tests or
/// custom clients), delegates to that client. Otherwise uses the platform
/// two-phase IO transport so dead VPN/proxy connections fail within
/// [connectTimeout] while healthy slow-thinking models still keep the full
/// [idleTimeout] waiting for response headers.
Future<http.StreamedResponse> sendLlmStreamRequest({
  required Uri uri,
  required Map<String, String> headers,
  required String body,
  required Duration idleTimeout,
  Duration connectTimeout = kDefaultLlmConnectTimeout,
  http.Client? injectedClient,
  http.Client Function()? streamClientFactory,
  Future<void>? abortTrigger,
}) async {
  if (injectedClient == null && streamClientFactory == null) {
    return platform_transport.sendPlatformLlmStreamRequest(
      uri: uri,
      headers: headers,
      body: body,
      connectTimeout: connectTimeout,
      idleTimeout: idleTimeout,
      abortTrigger: abortTrigger,
    );
  }

  final client = injectedClient ?? streamClientFactory!();
  final owned = injectedClient == null;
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
    if (!owned) {
      return response;
    }
    transferred = true;
    return http.StreamedResponse(
      _closeClientWhenStreamFinishes(response.stream, client),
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
    if (owned && !transferred) {
      client.close();
    }
  }
}

/// Converts a raw transport exception into a structured [LlmRequestException]
/// while preserving [TimeoutException] subtyping via [LlmTimeoutException].
Object wrapLlmTransportError(
  Object error, {
  required LlmRequestPhase phase,
  required String? host,
  Duration? timeoutDuration,
}) {
  if (error is LlmRequestException || error is http.RequestAbortedException) {
    return error;
  }
  if (error is TimeoutException) {
    final kind = phase == LlmRequestPhase.connecting
        ? LlmFailureKind.connectTimeout
        : phase == LlmRequestPhase.streaming
            ? LlmFailureKind.streamInterrupted
            : LlmFailureKind.responseTimeout;
    return LlmTimeoutException(
      kind: kind,
      phase: phase,
      message: error.message ??
          (kind == LlmFailureKind.connectTimeout
              ? 'connect timeout'
              : 'response timeout'),
      duration: error.duration ?? timeoutDuration,
      host: host,
      detail: error.toString(),
      cause: error,
    );
  }
  if (error is HandshakeException || error is TlsException) {
    final classified = LlmFailureClassifier.classify(error);
    return LlmNetworkException(
      kind: classified.kind,
      phase: phase,
      host: host,
      detail: error.toString(),
      cause: error,
    );
  }
  if (error is SocketException) {
    final classified = LlmFailureClassifier.classifySocketException(
      error,
      phase: phase,
      host: host,
    );
    if (classified.kind == LlmFailureKind.connectTimeout) {
      return LlmTimeoutException(
        kind: LlmFailureKind.connectTimeout,
        phase: phase,
        message: error.message,
        duration: timeoutDuration,
        host: classified.host ?? host,
        detail: error.toString(),
        cause: error,
      );
    }
    return LlmNetworkException(
      kind: classified.kind,
      phase: phase,
      host: classified.host ?? host,
      detail: error.toString(),
      cause: error,
    );
  }
  if (error is HttpException) {
    final kind = phase == LlmRequestPhase.streaming
        ? LlmFailureKind.streamInterrupted
        : LlmFailureKind.connectionReset;
    return LlmNetworkException(
      kind: kind,
      phase: phase,
      host: host ?? error.uri?.host,
      detail: error.message,
      cause: error,
    );
  }
  if (error is http.ClientException) {
    final classified = LlmFailureClassifier.classify(error);
    if (classified.kind == LlmFailureKind.connectTimeout ||
        classified.kind == LlmFailureKind.responseTimeout) {
      return LlmTimeoutException(
        kind: classified.kind,
        phase: classified.phase ?? phase,
        message: error.message,
        duration: timeoutDuration,
        host: classified.host ?? host ?? error.uri?.host,
        detail: error.message,
        cause: error,
      );
    }
    if (classified.kind != LlmFailureKind.unknown) {
      return LlmNetworkException(
        kind: classified.kind,
        phase: classified.phase ?? phase,
        httpStatus: classified.httpStatus,
        host: classified.host ?? host ?? error.uri?.host,
        detail: error.message,
        cause: error,
      );
    }
  }
  return error;
}

/// Decodes a non-SSE response body while tolerating non-JSON gateway error
/// pages (e.g. HTML 502/503/504) and stamping HTTP status metadata.
Map<String, dynamic> decodeNonSseFallbackPayload({
  required String responseText,
  required int statusCode,
  String? reasonPhrase,
  String? retryAfterHeader,
  String? host,
  bool includeStatusOnSuccess = false,
}) {
  final isErrorStatus = statusCode < 200 || statusCode >= 300;
  final includeMetadata = isErrorStatus || includeStatusOnSuccess;
  final trimmed = responseText.trim();
  final metadata = <String, dynamic>{
    if (includeMetadata) '_http_status': statusCode,
    if (includeMetadata && reasonPhrase != null && reasonPhrase.isNotEmpty)
      '_http_reason': reasonPhrase,
    if (isErrorStatus &&
        retryAfterHeader != null &&
        retryAfterHeader.trim().isNotEmpty)
      '_retry_after': retryAfterHeader.trim(),
    if (isErrorStatus && host != null && host.isNotEmpty) '_http_host': host,
  };

  if (trimmed.isEmpty) {
    return metadata;
  }

  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) {
      return <String, dynamic>{
        ...decoded,
        ...metadata,
      };
    }
    if (isErrorStatus) {
      return <String, dynamic>{
        ...metadata,
        'error': {'message': _truncateErrorBody(trimmed)},
      };
    }
    return metadata;
  } on FormatException {
    if (!isErrorStatus) rethrow;
    return <String, dynamic>{
      ...metadata,
      'error': {'message': _truncateErrorBody(trimmed)},
    };
  }
}

/// Extracts an [LlmNetworkException] when a non-SSE fallback payload carries an
/// HTTP error status or provider error object.
LlmNetworkException? extractHttpFallbackError(
  Map<String, dynamic> fallbackJson, {
  String? fallbackHost,
}) {
  final error = fallbackJson['error'];
  final status = fallbackJson['_http_status'];
  if (error == null && (status is! int || status < 400)) {
    return null;
  }
  final statusCode = status is int ? status : null;
  final host = (fallbackJson['_http_host'] as String?) ?? fallbackHost;
  final retryAfter =
      LlmFailureClassifier.parseRetryAfter(fallbackJson['_retry_after'] as String?);
  final serverMessage = _extractServerMessage(error) ??
      (fallbackJson['_http_reason'] as String?);

  if (statusCode != null && statusCode >= 400) {
    final classified = LlmFailureClassifier.fromHttpStatus(
      statusCode: statusCode,
      host: host,
      serverMessage: serverMessage,
      retryAfter: retryAfter,
      phase: LlmRequestPhase.responseBody,
    );
    return LlmNetworkException(
      kind: classified.kind,
      phase: LlmRequestPhase.responseBody,
      httpStatus: statusCode,
      retryAfter: retryAfter,
      host: host,
      serverMessage: serverMessage,
      detail: '模型服务返回错误 (HTTP $statusCode)'
          '${serverMessage != null && serverMessage.isNotEmpty ? '：$serverMessage' : ''}',
    );
  }

  return LlmNetworkException(
    kind: LlmFailureKind.unknown,
    phase: LlmRequestPhase.responseBody,
    host: host,
    serverMessage: serverMessage,
    detail: '模型服务返回错误'
        '${serverMessage != null && serverMessage.isNotEmpty ? '：$serverMessage' : ''}',
  );
}

String? _extractServerMessage(Object? error) {
  if (error is String && error.trim().isNotEmpty) {
    return _truncateErrorBody(error.trim());
  }
  if (error is Map) {
    final message = error['message'];
    if (message is String && message.trim().isNotEmpty) {
      return _truncateErrorBody(message.trim());
    }
    final type = error['type'] ?? error['code'];
    if (type is String && type.trim().isNotEmpty) {
      return _truncateErrorBody(type.trim());
    }
  }
  return null;
}

String _truncateErrorBody(String value) {
  final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= 240) return normalized;
  return '${normalized.substring(0, 240)}...';
}

Stream<List<int>> _closeClientWhenStreamFinishes(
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
