import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../models/mcp/remote_mcp_server.dart';
import '../attachments/image_payload_normalizer.dart';

/// Stable failure code and safe message for generic remote MCP operations.
class RemoteMcpException implements Exception {
  const RemoteMcpException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// One validated image content block returned by a remote MCP `tools/call`.
class RemoteMcpImageBlock {
  const RemoteMcpImageBlock({
    required this.mimeType,
    required this.base64Data,
    this.byteSize,
    this.width,
    this.height,
  });

  final String mimeType;
  final String base64Data;
  final int? byteSize;
  final int? width;
  final int? height;

  String get dataUrl => 'data:$mimeType;base64,$base64Data';
}

/// Bounded result of one `tools/call` invocation on a remote MCP server.
class RemoteMcpCallOutcome {
  const RemoteMcpCallOutcome({
    required this.content,
    this.isError = false,
    this.truncated = false,
    this.images = const <RemoteMcpImageBlock>[],
    this.omittedImageCount = 0,
  });

  final String content;
  final bool isError;
  final bool truncated;
  final List<RemoteMcpImageBlock> images;
  final int omittedImageCount;
}

/// Generic MCP Streamable HTTP client supporting discovery and tool calls.
class RemoteMcpClient {
  RemoteMcpClient({
    required Uri endpoint,
    Map<String, String> authHeaders = const <String, String>{},
    Map<String, String> authQueryParams = const <String, String>{},
    http.Client? client,
    Duration requestTimeout = const Duration(seconds: 30),
  })  : _endpoint = endpoint,
        _authHeaders = Map<String, String>.unmodifiable(authHeaders),
        _authQueryParams = Map<String, String>.unmodifiable(authQueryParams),
        _client = client ?? http.Client(),
        _requestTimeout = requestTimeout;

  static const _clientProtocolVersion = '2025-03-26';
  static const _maxResponseBytes = 512 * 1024;
  static const _maxResultRunes = 12000;
  static const _maxImagesPerCall = 3;
  static const _maxToolPages = 5;
  static const _maxToolsPerServer = 100;
  static final _protocolPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final _sessionPattern = RegExp(r'^[\x21-\x7e]{1,256}$');

  final Uri _endpoint;
  final Map<String, String> _authHeaders;
  final Map<String, String> _authQueryParams;
  final http.Client _client;
  final Duration _requestTimeout;
  final _operations = <_RemoteMcpOperation>{};
  var _nextId = 0;
  var _closed = false;

  @override
  String toString() =>
      'RemoteMcpClient(origin: ${RemoteMcpServerConfig.originPreviewForUrl(_endpoint.toString())})';

  /// Negotiates the MCP session and discovers available tools via `tools/list`.
  Future<List<RemoteMcpToolDescriptor>> discoverTools({
    required Future<bool> Function() active,
  }) =>
      _operate(active, (operation) async {
        final session = await _initialize(operation);
        try {
          return await _listTools(operation, session);
        } finally {
          await _terminateSessionBestEffort(operation, session);
        }
      });

  /// Executes one remote tool call inside a verified MCP session.
  Future<RemoteMcpCallOutcome> callTool({
    required String toolName,
    required Map<String, dynamic> arguments,
    required Future<bool> Function() active,
  }) =>
      _operate(active, (operation) async {
        final session = await _initialize(operation);
        try {
          final response = await _rpc(
            operation,
            'tools/call',
            session: session,
            params: {
              'name': toolName,
              'arguments': arguments,
            },
          );
          return _parseCallOutcome(response.result);
        } finally {
          await _terminateSessionBestEffort(operation, session);
        }
      });

  /// Cancels active requests and releases this client's HTTP transport.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final operation in _operations) {
      operation.abort();
    }
    _client.close();
  }

  Future<T> _operate<T>(
    Future<bool> Function() active,
    Future<T> Function(_RemoteMcpOperation) execute,
  ) async {
    if (_closed) throw _revoked;
    final operation = _RemoteMcpOperation(active);
    _operations.add(operation);
    try {
      Future<T> run() async {
        try {
          final result = await execute(operation);
          await operation.requireActive();
          return result;
        } on http.ClientException {
          await operation.requireActive();
          throw _remoteError;
        }
      }

      return await Future.any<T>([
        run(),
        operation.aborted.then<T>((_) => throw _revoked),
      ]).timeout(_requestTimeout);
    } on TimeoutException {
      throw const RemoteMcpException(
        'mcp_timeout',
        'The remote MCP server timed out.',
      );
    } on FormatException {
      throw _protocolError;
    } finally {
      operation.abort();
      _operations.remove(operation);
    }
  }

  Future<_McpSession> _initialize(_RemoteMcpOperation operation) async {
    final initialized = await _rpc(
      operation,
      'initialize',
      params: const {
        'protocolVersion': _clientProtocolVersion,
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': 'FlutterAIChat', 'version': '1.0'},
      },
    );
    final rawVersion = initialized.result['protocolVersion'];
    final capabilities = initialized.result['capabilities'];
    if (rawVersion is! String ||
        !_protocolPattern.hasMatch(rawVersion) ||
        capabilities is! Map) {
      throw _protocolError;
    }
    final sessionId = initialized.responseSessionId;
    if (sessionId != null &&
        _sessionPattern.matchAsPrefix(sessionId)?.end != sessionId.length) {
      throw _protocolError;
    }
    final session = _McpSession(
      protocolVersion: rawVersion,
      sessionId: sessionId,
    );
    final notification = await _send(
      operation,
      'POST',
      headers: _mcpHeaders(session: session),
      body: const {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
    );
    if (notification.statusCode == 401 || notification.statusCode == 403) {
      await _discard(notification);
      throw _authFailed;
    }
    if (notification.statusCode != 202 &&
        notification.statusCode != 200 &&
        notification.statusCode != 204) {
      await _discard(notification);
      throw _protocolError;
    }
    await for (final _ in _boundedBody(notification)) {}
    return session;
  }

  Future<List<RemoteMcpToolDescriptor>> _listTools(
    _RemoteMcpOperation operation,
    _McpSession session,
  ) async {
    final discovered = <RemoteMcpToolDescriptor>[];
    final seenNames = <String>{};
    String? cursor;
    for (var page = 0; page < _maxToolPages; page++) {
      final response = await _rpc(
        operation,
        'tools/list',
        session: session,
        params: {
          if (cursor != null) 'cursor': cursor,
        },
      );
      final rawTools = response.result['tools'];
      if (rawTools is! List) throw _protocolError;
      for (final rawTool in rawTools) {
        if (discovered.length >= _maxToolsPerServer) break;
        final descriptor = _parseToolDescriptor(rawTool);
        if (descriptor != null && seenNames.add(descriptor.name)) {
          discovered.add(descriptor);
        }
      }
      final nextCursor = response.result['nextCursor'];
      if (nextCursor is! String ||
          nextCursor.isEmpty ||
          discovered.length >= _maxToolsPerServer) {
        break;
      }
      cursor = nextCursor;
    }
    return List<RemoteMcpToolDescriptor>.unmodifiable(discovered);
  }

  RemoteMcpToolDescriptor? _parseToolDescriptor(Object? raw) {
    if (raw is! Map) return null;
    final rawName = raw['name'];
    if (rawName is! String || rawName.trim().isEmpty) return null;
    final annotations = raw['annotations'] is Map
        ? raw['annotations'] as Map
        : const <Object?, Object?>{};
    final rawTitle = raw['title'] ?? annotations['title'];
    final rawDescription = raw['description'];
    return RemoteMcpToolDescriptor(
      name: rawName.trim(),
      title: rawTitle is String && rawTitle.trim().isNotEmpty
          ? _boundString(rawTitle.trim(), 120)
          : null,
      description: rawDescription is String && rawDescription.trim().isNotEmpty
          ? _boundString(rawDescription.trim(), 1000)
          : null,
      inputSchema: sanitizeMcpInputSchema(raw['inputSchema']),
      readOnlyHint: annotations['readOnlyHint'] is bool
          ? annotations['readOnlyHint'] as bool
          : null,
      destructiveHint: annotations['destructiveHint'] is bool
          ? annotations['destructiveHint'] as bool
          : null,
      idempotentHint: annotations['idempotentHint'] is bool
          ? annotations['idempotentHint'] as bool
          : null,
    );
  }

  RemoteMcpCallOutcome _parseCallOutcome(Map<String, dynamic> result) {
    final rawIsError = result['isError'];
    if (rawIsError != null && rawIsError is! bool) {
      throw _protocolError;
    }
    final isError = rawIsError == true;
    final sections = <String>[];
    final images = <RemoteMcpImageBlock>[];
    var omittedImageCount = 0;
    final content = result['content'];
    if (content != null && content is! List) {
      throw _protocolError;
    }
    if (content is List) {
      for (final block in content) {
        if (block is! Map) continue;
        final type = block['type'];
        if (type == 'text' && block['text'] is String) {
          final text = (block['text'] as String).trim();
          if (text.isNotEmpty) sections.add(text);
        } else if (type == 'resource' && block['resource'] is Map) {
          final resource = block['resource'] as Map;
          final uri = resource['uri'] is String ? resource['uri'] as String : null;
          final text = resource['text'] is String
              ? (resource['text'] as String).trim()
              : '';
          if (text.isNotEmpty) {
            sections.add(uri != null && uri.isNotEmpty
                ? 'Resource ($uri):\n$text'
                : text);
          } else if (uri != null && uri.isNotEmpty) {
            sections.add('[Resource content omitted: $uri]');
          }
        } else if (type == 'resource_link' && block['uri'] is String) {
          final label = block['name'] is String && (block['name'] as String).isNotEmpty
              ? '${block['name']} (${block['uri']})'
              : block['uri'] as String;
          sections.add('Resource link: $label');
        } else if (type == 'image') {
          final parsedImage =
              isError ? null : _parseImageBlock(block);
          if (parsedImage == null) {
            final rawMime = block['mimeType'];
            final mime = rawMime is String && rawMime.trim().isNotEmpty
                ? rawMime.trim()
                : 'image';
            sections.add('[Binary image content omitted: $mime]');
          } else if (images.length < _maxImagesPerCall) {
            images.add(parsedImage);
            final dims = parsedImage.width != null && parsedImage.height != null
                ? ' (${parsedImage.width}x${parsedImage.height})'
                : '';
            sections.add(
              '[Attached image ${images.length}: ${parsedImage.mimeType}$dims]',
            );
          } else {
            omittedImageCount++;
          }
        } else if (type == 'audio') {
          final mime = block['mimeType'] is String ? block['mimeType'] as String : type;
          sections.add('[Binary $type content omitted: $mime]');
        }
      }
    }
    if (omittedImageCount > 0) {
      sections.add(
        '[Additional $omittedImageCount image(s) omitted due to limit of $_maxImagesPerCall]',
      );
    }
    if (sections.isEmpty && result['structuredContent'] != null) {
      try {
        sections.add(jsonEncode(result['structuredContent']));
      } catch (_) {
        // Ignore unencodable structuredContent fallback.
      }
    }
    final combined = sections.join('\n\n').trim();
    if (combined.isEmpty) {
      return RemoteMcpCallOutcome(
        content: isError
            ? 'Remote tool reported an error without details.'
            : 'Tool completed with no text output.',
        isError: isError,
        truncated: omittedImageCount > 0,
        images: List<RemoteMcpImageBlock>.unmodifiable(images),
        omittedImageCount: omittedImageCount,
      );
    }
    final bounded = String.fromCharCodes(combined.runes.take(_maxResultRunes));
    final textTruncated = bounded.length != combined.length;
    return RemoteMcpCallOutcome(
      content: textTruncated ? '$bounded\n[MCP result truncated]' : combined,
      isError: isError,
      truncated: textTruncated || omittedImageCount > 0,
      images: List<RemoteMcpImageBlock>.unmodifiable(images),
      omittedImageCount: omittedImageCount,
    );
  }

  RemoteMcpImageBlock? _parseImageBlock(Map<Object?, Object?> block) {
    final rawMime = block['mimeType'];
    final rawData = block['data'];
    if (rawMime is! String || rawData is! String) {
      return null;
    }
    final mime = rawMime.trim().toLowerCase();
    if (!ImagePayloadNormalizer.supportedMimeTypes.contains(mime)) {
      return null;
    }
    final normalizedData = rawData.replaceAll(RegExp(r'\s+'), '');
    if (normalizedData.isEmpty) {
      return null;
    }
    final Uint8List decoded;
    try {
      decoded = base64Decode(normalizedData);
    } on FormatException {
      return null;
    }
    if (decoded.isEmpty) {
      return null;
    }
    final dimensions = ImagePayloadNormalizer.readImageDimensions(decoded);
    return RemoteMcpImageBlock(
      mimeType: mime,
      base64Data: normalizedData,
      byteSize: decoded.length,
      width: dimensions?.width,
      height: dimensions?.height,
    );
  }

  Future<({Map<String, dynamic> result, String? responseSessionId})> _rpc(
    _RemoteMcpOperation operation,
    String method, {
    _McpSession? session,
    Map<String, Object?> params = const {},
  }) async {
    final id = ++_nextId;
    final response = await _send(
      operation,
      'POST',
      headers: _mcpHeaders(session: session),
      body: {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params},
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      await _discard(response);
      throw _authFailed;
    }
    if (response.statusCode != 200) {
      await _discard(response);
      throw RemoteMcpException(
        'mcp_http_${response.statusCode}',
        'The remote MCP server returned HTTP ${response.statusCode}.',
      );
    }
    final type = _mediaType(response);
    if (type != 'application/json' && type != 'text/event-stream') {
      await _discard(response);
      throw _protocolError;
    }
    final result = type == 'text/event-stream'
        ? await _sseResult(response, id)
        : _rpcResult(jsonDecode(await _readText(response)), id);
    await operation.requireActive();
    return (
      result: result,
      responseSessionId: response.headers['mcp-session-id'],
    );
  }

  Future<void> _terminateSessionBestEffort(
    _RemoteMcpOperation operation,
    _McpSession session,
  ) async {
    final sessionId = session.sessionId;
    if (_closed ||
        operation.isAborted ||
        sessionId == null ||
        sessionId.isEmpty) {
      return;
    }
    try {
      if (!await operation.active()) return;
    } catch (_) {
      return;
    }
    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'DELETE',
        _buildRequestUri(),
        abortTrigger: Future.any<void>([operation.aborted, abort.future]),
      )
        ..followRedirects = false
        ..headers.addAll({
          ..._authHeaders,
          'MCP-Protocol-Version': session.protocolVersion,
          'Mcp-Session-Id': sessionId,
        });
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 2));
      await _discard(response).timeout(const Duration(seconds: 1));
    } catch (_) {
      if (!abort.isCompleted) abort.complete();
    }
  }

  /// Constructs a single-request URI with query-parameter credentials attached.
  /// Never mutates [_endpoint] and never exposes secrets in exception messages.
  Uri _buildRequestUri() {
    if (_authQueryParams.isEmpty) return _endpoint;
    final merged = <String, List<String>>{};
    _endpoint.queryParametersAll.forEach((key, values) {
      merged[key] = List<String>.from(values);
    });
    for (final entry in _authQueryParams.entries) {
      final key = entry.key.trim();
      final secret = entry.value.trim();
      if (RemoteMcpServerConfig.validateAuthQueryParamName(key) != null) {
        throw const RemoteMcpException(
          'mcp_invalid_query_param',
          'The authentication query parameter name is invalid.',
        );
      }
      if (RemoteMcpServerConfig.validateAuthSecret(secret) != null) {
        throw const RemoteMcpException(
          'mcp_invalid_secret',
          'The authentication secret is invalid.',
        );
      }
      merged[key] = <String>[secret];
    }
    return _endpoint.replace(queryParameters: merged);
  }

  Map<String, String> _mcpHeaders({_McpSession? session}) => {
        ..._authHeaders,
        'Accept': 'application/json, text/event-stream',
        'Content-Type': 'application/json',
        if (session != null) 'MCP-Protocol-Version': session.protocolVersion,
        if (session?.sessionId != null) 'Mcp-Session-Id': session!.sessionId!,
      };

  Future<http.StreamedResponse> _send(
    _RemoteMcpOperation operation,
    String method, {
    required Map<String, String> headers,
    Map<String, Object?>? body,
  }) async {
    await operation.requireActive();
    final request = http.AbortableRequest(
      method,
      _buildRequestUri(),
      abortTrigger: operation.aborted,
    )
      ..followRedirects = false
      ..headers.addAll(headers);
    if (body != null) request.body = jsonEncode(body);
    final response = await _client.send(request);
    try {
      await operation.requireActive();
    } catch (_) {
      await _discard(response);
      rethrow;
    }
    return response;
  }

  String _mediaType(http.StreamedResponse response) =>
      (response.headers['content-type'] ?? '')
          .split(';')
          .first
          .trim()
          .toLowerCase();

  Future<void> _discard(http.StreamedResponse response) =>
      response.stream.listen(null, onError: (Object _) {}).cancel();

  Stream<List<int>> _boundedBody(http.StreamedResponse response) async* {
    if ((response.contentLength ?? 0) > _maxResponseBytes) {
      await _discard(response);
      throw _tooLarge;
    }
    var bytes = 0;
    await for (final chunk in response.stream) {
      bytes += chunk.length;
      if (bytes > _maxResponseBytes) throw _tooLarge;
      yield chunk;
    }
  }

  Future<String> _readText(http.StreamedResponse response) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in _boundedBody(response)) {
      buffer.add(chunk);
    }
    return utf8.decode(buffer.takeBytes());
  }

  Future<Map<String, dynamic>> _sseResult(
    http.StreamedResponse response,
    int id,
  ) async {
    final data = <String>[];
    String? event;
    final lines = _boundedBody(response)
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    Map<String, dynamic>? dispatchFrame() {
      if (data.isEmpty) return null;
      final raw = data.join('\n');
      data.clear();
      if (event != null && event != 'message') {
        return null;
      }
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (_isIgnorableServerMessage(decoded)) return null;
      return _rpcResult(decoded, id);
    }

    await for (final line in lines) {
      if (line.isEmpty) {
        final result = dispatchFrame();
        event = null;
        if (result != null) return result;
        continue;
      }
      if (line.startsWith(':')) continue;
      final delimiter = line.indexOf(':');
      final field = delimiter < 0 ? line : line.substring(0, delimiter);
      final value = delimiter < 0 ? '' : line.substring(delimiter + 1);
      final fieldValue = value.startsWith(' ') ? value.substring(1) : value;
      if (field == 'event') event = fieldValue;
      if (field == 'data') data.add(fieldValue);
    }
    final trailing = dispatchFrame();
    if (trailing != null) return trailing;
    throw _protocolError;
  }

  bool _isIgnorableServerMessage(Object? envelope) =>
      envelope is Map &&
      envelope['jsonrpc'] == '2.0' &&
      envelope['method'] is String &&
      !envelope.containsKey('result') &&
      !envelope.containsKey('error');

  Map<String, dynamic> _rpcResult(Object? envelope, int id) {
    if (envelope is! Map<String, dynamic> ||
        envelope['jsonrpc'] != '2.0' ||
        envelope['id'] is! int ||
        envelope['id'] != id ||
        envelope.containsKey('method') ||
        envelope.containsKey('result') == envelope.containsKey('error')) {
      throw _protocolError;
    }
    if (envelope['error'] case {'code': int _, 'message': final String msg}) {
      final safeMessage = _boundString(_redactSecrets(msg.trim()), 240);
      throw RemoteMcpException(
        'mcp_remote_error',
        safeMessage.isEmpty
            ? 'The remote MCP server rejected this request.'
            : safeMessage,
      );
    }
    final result = envelope['result'];
    if (result is! Map<String, dynamic>) throw _protocolError;
    return result;
  }

  String _redactSecrets(String message) {
    var sanitized = message;
    for (final rawSecret in [
      ..._authQueryParams.values,
      ..._authHeaders.values,
    ]) {
      final secret = rawSecret.trim();
      if (secret.isEmpty) continue;
      sanitized = sanitized.replaceAll(secret, '[REDACTED]');
      final encoded = Uri.encodeQueryComponent(secret);
      if (encoded != secret) {
        sanitized = sanitized.replaceAll(encoded, '[REDACTED]');
      }
      if (secret.startsWith('Bearer ')) {
        final token = secret.substring('Bearer '.length).trim();
        if (token.isNotEmpty) {
          sanitized = sanitized.replaceAll(token, '[REDACTED]');
        }
      }
    }
    return sanitized;
  }

  static String _boundString(String value, int maxRunes) {
    final runes = value.runes;
    if (runes.length <= maxRunes) return value;
    return String.fromCharCodes(runes.take(maxRunes));
  }
}

class _McpSession {
  const _McpSession({
    required this.protocolVersion,
    required this.sessionId,
  });

  final String protocolVersion;
  final String? sessionId;
}

class _RemoteMcpOperation {
  _RemoteMcpOperation(this.active);

  final Future<bool> Function() active;
  final _abort = Completer<void>();

  Future<void> get aborted => _abort.future;
  bool get isAborted => _abort.isCompleted;

  Future<void> requireActive() async {
    if (isAborted) throw _revoked;
    final bool enabled;
    try {
      enabled = await active();
    } catch (_) {
      throw _revoked;
    }
    if (!enabled || isAborted) throw _revoked;
  }

  void abort() {
    if (!isAborted) _abort.complete();
  }
}

const _revoked = RemoteMcpException(
  'mcp_revoked',
  'The remote MCP connection is no longer enabled.',
);
const _authFailed = RemoteMcpException(
  'mcp_auth_failed',
  'Authentication with the remote MCP server failed.',
);
const _protocolError = RemoteMcpException(
  'mcp_protocol_error',
  'The remote MCP server returned an unsupported protocol response.',
);
const _remoteError = RemoteMcpException(
  'mcp_remote_error',
  'Could not reach the remote MCP server.',
);
const _tooLarge = RemoteMcpException(
  'mcp_response_too_large',
  'The remote MCP response exceeded its size limit.',
);
