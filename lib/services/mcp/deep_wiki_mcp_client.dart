import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Stable failure code and safe message for the built-in DeepWiki connection.
class DeepWikiMcpException implements Exception {
  const DeepWikiMcpException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// MCP connection for the fixed public repository structure tool.
class DeepWikiMcpClient {
  /// Accepts a dedicated HTTP client for testing or host composition.
  DeepWikiMcpClient({http.Client? client}) : _client = client ?? http.Client();

  static final _deepWiki = Uri.https('mcp.deepwiki.com', '/mcp');
  static const _version = '2025-03-26';
  static const _toolName = 'read_wiki_structure';
  static const _timeLimit = Duration(seconds: 15);
  static const _responseBytes = 256 * 1024;
  static const _resultRunes = 12000;
  static final _repositoryPattern = RegExp(
      r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/[A-Za-z0-9._-]{1,100}$');
  static final _sessionPattern = RegExp(r'^[\x21-\x7e]{1,256}$');

  final http.Client _client;
  final _operations = <_Operation>{};
  var _nextId = 0;
  var _closed = false;

  /// Negotiates the connection and checks the single permitted tool schema.
  Future<void> verify({required Future<bool> Function() active}) =>
      _operate(active, (operation) async {
        final sessionId = await _initialize(operation);
        await _terminateSessionBestEffort(operation, sessionId);
      });

  /// Returns bounded text for a repository GitHub exposes to anonymous callers.
  Future<String> readStructure(
    String repository, {
    required Future<bool> Function() active,
  }) async {
    if (_repositoryPattern.matchAsPrefix(repository)?.end !=
            repository.length ||
        repository.endsWith('/.') ||
        repository.endsWith('/..')) {
      throw const DeepWikiMcpException('deepwiki_invalid_repository',
          'Enter a GitHub repository as owner/repo.');
    }
    return _operate(active, (operation) async {
      final publicRepository = await _confirmPublic(operation, repository);
      final sessionId = await _initialize(operation);
      try {
        final response = await _rpc(operation, 'tools/call',
            initialized: true,
            sessionId: sessionId,
            params: {
              'name': _toolName,
              'arguments': {'repoName': publicRepository},
            });
        return _structureText(response.result);
      } finally {
        await _terminateSessionBestEffort(operation, sessionId);
      }
    });
  }

  /// Cancels active requests and releases this client's transport.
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
    Future<T> Function(_Operation) execute,
  ) async {
    if (_closed) throw _revoked;
    final operation = _Operation(active);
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
      ]).timeout(_timeLimit);
    } on TimeoutException {
      throw const DeepWikiMcpException(
          'deepwiki_timeout', 'The repository request timed out.');
    } on FormatException {
      throw _protocolError;
    } finally {
      operation.abort();
      _operations.remove(operation);
    }
  }

  Future<String> _confirmPublic(_Operation operation, String repository) async {
    final uri = Uri(
      scheme: 'https',
      host: 'api.github.com',
      pathSegments: ['repos', ...repository.split('/')],
    );
    final response = await _send(operation, 'GET', uri, headers: const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'FlutterAIChat',
    });
    if (response.statusCode != 200 ||
        _mediaType(response) != 'application/json') {
      await _discard(response);
      throw _repositoryUnavailable;
    }
    final Object? metadata;
    try {
      metadata = jsonDecode(await _readText(response));
    } on FormatException {
      throw _repositoryUnavailable;
    }
    await operation.requireActive();
    if (metadata
        case {
          'private': false,
          'visibility': 'public',
          'full_name': final String name,
        } when name.toLowerCase() == repository.toLowerCase()) {
      return name;
    }
    throw _repositoryUnavailable;
  }

  Future<String?> _initialize(_Operation operation) async {
    final initialized = await _rpc(operation, 'initialize', params: const {
      'protocolVersion': _version,
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'FlutterAIChat', 'version': '1.0'},
    });
    final capabilities = initialized.result['capabilities'];
    if (initialized.result['protocolVersion'] != _version ||
        capabilities is! Map ||
        capabilities['tools'] is! Map) {
      throw _protocolError;
    }
    final sessionId = initialized.responseSessionId;
    if (sessionId != null &&
        _sessionPattern.matchAsPrefix(sessionId)?.end != sessionId.length) {
      throw _protocolError;
    }
    final notification = await _send(
      operation,
      'POST',
      _deepWiki,
      headers: _mcpHeaders(initialized: true, sessionId: sessionId),
      body: const {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
    );
    if (notification.statusCode != 202 ||
        (notification.contentLength ?? 0) > 0) {
      await _discard(notification);
      throw _protocolError;
    }
    await for (final chunk in notification.stream) {
      if (chunk.isNotEmpty) throw _protocolError;
    }
    final list = await _rpc(operation, 'tools/list',
        initialized: true, sessionId: sessionId);
    _validateTools(list.result);
    return sessionId;
  }

  void _validateTools(Map<String, dynamic> result) {
    final tools = result['tools'];
    if (tools is! List || result['nextCursor'] != null) {
      throw _toolUnavailable;
    }
    final matches =
        tools.whereType<Map>().where((tool) => tool['name'] == _toolName);
    if (matches.length != 1) throw _toolUnavailable;
    final schema = matches.single['inputSchema'];
    if (schema
        case {
          'type': 'object',
          'additionalProperties': false,
          'required': ['repoName'],
          'properties': final Map properties,
        }
        when schema.keys.every(const {
              'type',
              'additionalProperties',
              'required',
              'properties',
              r'$schema',
              'description',
              'title',
            }.contains) &&
            properties.length == 1) {
      final repository = properties['repoName'];
      if (repository is Map &&
          repository['type'] == 'string' &&
          repository.keys
              .every(const {'type', 'description', 'title'}.contains)) {
        return;
      }
    }
    throw _toolUnavailable;
  }

  String _structureText(Map<String, dynamic> result) {
    if (result['isError'] == true) throw _remoteError;
    if (result['isError'] != null && result['isError'] != false) {
      throw _protocolError;
    }
    final content = result['content'];
    if (content is! List || content.isEmpty) throw _protocolError;
    final sections = <String>[];
    for (final block in content) {
      if (block case {'type': 'text', 'text': final String text}) {
        sections.add(text);
      } else {
        throw _protocolError;
      }
    }
    final text = sections.join('\n').trim();
    if (text.isEmpty) throw _protocolError;
    final bounded = String.fromCharCodes(text.runes.take(_resultRunes));
    return bounded.length == text.length
        ? text
        : '$bounded\n[DeepWiki result truncated]';
  }

  Future<({Map<String, dynamic> result, String? responseSessionId})> _rpc(
    _Operation operation,
    String method, {
    bool initialized = false,
    String? sessionId,
    Map<String, Object?> params = const {},
  }) async {
    final id = ++_nextId;
    final response = await _send(
      operation,
      'POST',
      _deepWiki,
      headers: _mcpHeaders(initialized: initialized, sessionId: sessionId),
      body: {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params},
    );
    if (response.statusCode != 200) {
      await _discard(response);
      throw _remoteError;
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
      responseSessionId: response.headers['mcp-session-id']
    );
  }

  Future<void> _terminateSessionBestEffort(
    _Operation operation,
    String? sessionId,
  ) async {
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
        _deepWiki,
        abortTrigger: Future.any<void>([operation.aborted, abort.future]),
      )
        ..followRedirects = false
        ..headers.addAll({
          'MCP-Protocol-Version': _version,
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

  Map<String, String> _mcpHeaders({
    required bool initialized,
    required String? sessionId,
  }) =>
      {
        'Accept': 'application/json, text/event-stream',
        'Content-Type': 'application/json',
        if (initialized) 'MCP-Protocol-Version': _version,
        if (sessionId != null) 'Mcp-Session-Id': sessionId,
      };

  Future<http.StreamedResponse> _send(
    _Operation operation,
    String method,
    Uri uri, {
    required Map<String, String> headers,
    Map<String, Object?>? body,
  }) async {
    await operation.requireActive();
    final request =
        http.AbortableRequest(method, uri, abortTrigger: operation.aborted)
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
    if ((response.contentLength ?? 0) > _responseBytes) {
      await _discard(response);
      throw _tooLarge;
    }
    var bytes = 0;
    await for (final chunk in response.stream) {
      bytes += chunk.length;
      if (bytes > _responseBytes) throw _tooLarge;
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
      http.StreamedResponse response, int id) async {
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
    if (envelope['error'] case {'code': int _, 'message': String _}) {
      throw _remoteError;
    }
    final result = envelope['result'];
    if (result is! Map<String, dynamic>) throw _protocolError;
    return result;
  }
}

class _Operation {
  _Operation(this.active);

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

const _revoked = DeepWikiMcpException(
    'deepwiki_revoked', 'The DeepWiki connection is no longer enabled.');
const _repositoryUnavailable = DeepWikiMcpException(
    'deepwiki_repository_unavailable',
    'GitHub did not confirm this public repository.');
const _toolUnavailable = DeepWikiMcpException('deepwiki_tool_unavailable',
    'The required DeepWiki tool schema is unavailable.');
const _protocolError = DeepWikiMcpException('deepwiki_protocol_error',
    'DeepWiki returned an unsupported protocol response.');
const _remoteError = DeepWikiMcpException('deepwiki_remote_error',
    'The remote service could not complete this request.');
const _tooLarge = DeepWikiMcpException('deepwiki_response_too_large',
    'The remote response exceeded its size limit.');
