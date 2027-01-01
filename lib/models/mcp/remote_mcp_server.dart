import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Authentication mode for a remote Streamable HTTP MCP server.
enum RemoteMcpAuthMode {
  none,
  bearer,
  customHeader,
  queryParam;

  static RemoteMcpAuthMode fromName(Object? raw) {
    if (raw is String) {
      for (final value in values) {
        if (value.name == raw) return value;
      }
    }
    return RemoteMcpAuthMode.none;
  }
}

/// Metadata and JSON schema for one tool discovered from a remote MCP server.
class RemoteMcpToolDescriptor {
  const RemoteMcpToolDescriptor({
    required this.name,
    this.title,
    this.description,
    this.inputSchema = const <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    this.readOnlyHint,
    this.destructiveHint,
    this.idempotentHint,
    this.enabled = true,
  });

  /// Exact tool name advertised by the remote MCP server.
  final String name;

  /// Optional human-readable title provided by the server or its annotations.
  final String? title;

  /// Optional model-facing description provided by the server.
  final String? description;

  /// Sanitized JSON Schema object describing the tool's input arguments.
  final Map<String, dynamic> inputSchema;

  /// MCP annotation indicating the tool does not modify external state.
  final bool? readOnlyHint;

  /// MCP annotation indicating the tool may perform destructive updates.
  final bool? destructiveHint;

  /// MCP annotation indicating repeated identical calls have no extra effect.
  final bool? idempotentHint;

  /// Whether the user allows this discovered tool to be exposed to the model.
  final bool enabled;

  /// Read-only only when explicitly declared read-only and not destructive.
  bool get isReadOnly => readOnlyHint == true && destructiveHint != true;

  /// Destructive when explicitly marked destructive by server annotations.
  bool get isDestructive => destructiveHint == true;

  /// Display title falling back to the remote tool name.
  String get displayTitle {
    final trimmed = title?.trim();
    return trimmed != null && trimmed.isNotEmpty ? trimmed : name;
  }

  RemoteMcpToolDescriptor copyWith({
    String? name,
    String? title,
    String? description,
    Map<String, dynamic>? inputSchema,
    bool? readOnlyHint,
    bool? destructiveHint,
    bool? idempotentHint,
    bool? enabled,
  }) {
    return RemoteMcpToolDescriptor(
      name: name ?? this.name,
      title: title ?? this.title,
      description: description ?? this.description,
      inputSchema: inputSchema ?? this.inputSchema,
      readOnlyHint: readOnlyHint ?? this.readOnlyHint,
      destructiveHint: destructiveHint ?? this.destructiveHint,
      idempotentHint: idempotentHint ?? this.idempotentHint,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        if (title != null && title!.trim().isNotEmpty) 'title': title,
        if (description != null && description!.trim().isNotEmpty)
          'description': description,
        'inputSchema': inputSchema,
        if (readOnlyHint != null) 'readOnlyHint': readOnlyHint,
        if (destructiveHint != null) 'destructiveHint': destructiveHint,
        if (idempotentHint != null) 'idempotentHint': idempotentHint,
        'enabled': enabled,
      };

  static RemoteMcpToolDescriptor? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final rawTitle = raw['title'];
    final rawDescription = raw['description'];
    return RemoteMcpToolDescriptor(
      name: name.trim(),
      title: rawTitle is String && rawTitle.trim().isNotEmpty
          ? rawTitle.trim()
          : null,
      description: rawDescription is String && rawDescription.trim().isNotEmpty
          ? rawDescription.trim()
          : null,
      inputSchema: sanitizeMcpInputSchema(raw['inputSchema']),
      readOnlyHint:
          raw['readOnlyHint'] is bool ? raw['readOnlyHint'] as bool : null,
      destructiveHint: raw['destructiveHint'] is bool
          ? raw['destructiveHint'] as bool
          : null,
      idempotentHint:
          raw['idempotentHint'] is bool ? raw['idempotentHint'] as bool : null,
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : true,
    );
  }
}

/// Persisted configuration and discovered tool snapshot for one remote MCP server.
class RemoteMcpServerConfig {
  const RemoteMcpServerConfig({
    required this.id,
    required this.name,
    required this.endpointUrl,
    this.authMode = RemoteMcpAuthMode.none,
    this.authHeaderName,
    this.authQueryParamName,
    this.authSecret,
    this.connected = false,
    this.connectionRevision,
    this.discoveredTools = const <RemoteMcpToolDescriptor>[],
    this.lastVerifiedAt,
  });

  final String id;
  final String name;
  final String endpointUrl;
  final RemoteMcpAuthMode authMode;
  final String? authHeaderName;
  final String? authQueryParamName;
  final String? authSecret;
  final bool connected;
  final String? connectionRevision;
  final List<RemoteMcpToolDescriptor> discoveredTools;
  final DateTime? lastVerifiedAt;

  static const Set<String> _reservedHeaderNames = {
    'accept',
    'connection',
    'content-length',
    'content-type',
    'host',
    'mcp-protocol-version',
    'mcp-session-id',
    'transfer-encoding',
  };

  static const Set<String> _sensitiveQueryParamNames = {
    'key',
    'ak',
    'apikey',
    'api_key',
    'token',
    'access_token',
    'secret',
    'auth',
  };

  static final RegExp _headerNamePattern = RegExp(r'^[A-Za-z0-9-]+$');
  static final RegExp _queryParamNamePattern = RegExp(r'^[A-Za-z0-9_.-]{1,32}$');
  static final RegExp _slugStripPattern = RegExp(r'[^a-z0-9_]+');

  /// Whether this server has an active saved connection revision.
  bool get isConnected =>
      connected &&
      connectionRevision != null &&
      connectionRevision!.trim().isNotEmpty;

  /// Whether credentials are stored for the selected authentication mode.
  bool get hasStoredSecret =>
      authSecret != null && authSecret!.trim().isNotEmpty;

  /// Enabled discovered tools on this server.
  List<RemoteMcpToolDescriptor> get enabledTools =>
      discoveredTools.where((tool) => tool.enabled).toList(growable: false);

  /// Safe origin-only URL summary suitable for lists, errors, and semantics.
  String get originPreview => originPreviewForUrl(endpointUrl);

  /// Extracts a safe origin-only preview (`scheme://host[:port]`) for a URL.
  static String originPreviewForUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return trimmed.split(RegExp(r'[?#]')).first;
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme.toLowerCase()}://$host$port';
  }

  /// Safe human-readable summary of the authentication mode without exposing
  /// any credential or query string.
  String get authSummary {
    switch (authMode) {
      case RemoteMcpAuthMode.none:
        return '无认证';
      case RemoteMcpAuthMode.bearer:
        return 'Bearer Token（已安全隐藏）';
      case RemoteMcpAuthMode.customHeader:
        final header = authHeaderName?.trim() ?? '';
        return header.isEmpty
            ? '自定义请求头（已安全隐藏）'
            : '自定义请求头 $header（已安全隐藏）';
      case RemoteMcpAuthMode.queryParam:
        final param = authQueryParamName?.trim() ?? '';
        return param.isEmpty
            ? '查询参数（已安全隐藏）'
            : '查询参数 $param（已安全隐藏）';
    }
  }

  /// Builds outgoing HTTP auth headers without mutating config state.
  Map<String, String> buildAuthHeaders() {
    final secret = authSecret?.trim() ?? '';
    if (secret.isEmpty) return const <String, String>{};
    return switch (authMode) {
      RemoteMcpAuthMode.none => const <String, String>{},
      RemoteMcpAuthMode.bearer => {'Authorization': 'Bearer $secret'},
      RemoteMcpAuthMode.customHeader => (authHeaderName?.trim().isNotEmpty ??
              false)
          ? {authHeaderName!.trim(): secret}
          : const <String, String>{},
      RemoteMcpAuthMode.queryParam => const <String, String>{},
    };
  }

  /// Builds outgoing HTTP auth query parameters without mutating config state.
  Map<String, String> buildAuthQueryParams() {
    if (authMode != RemoteMcpAuthMode.queryParam) {
      return const <String, String>{};
    }
    final paramName = authQueryParamName?.trim() ?? '';
    final secret = authSecret?.trim() ?? '';
    if (paramName.isEmpty ||
        secret.isEmpty ||
        validateAuthQueryParamName(paramName) != null ||
        validateAuthSecret(secret) != null) {
      return const <String, String>{};
    }
    return <String, String>{paramName: secret};
  }

  /// Deterministic, provider-safe runtime tool name (`^[a-z0-9_-]{1,64}$`).
  /// Binds the server's origin so changing endpoints never inherits old trust.
  String runtimeToolNameFor(String remoteToolName) {
    final serverSlug = _compactSlug(name.isNotEmpty ? name : id, maxLength: 14);
    final toolSlug = _compactSlug(remoteToolName, maxLength: 32);
    final hash = sha256
        .convert(utf8.encode('$id\u0000$originPreview\u0000$remoteToolName'))
        .toString()
        .substring(0, 6);
    final candidate = 'mcp__${serverSlug}_${hash}__$toolSlug';
    if (candidate.length <= 64) return candidate;
    return candidate.substring(0, 64);
  }

  /// Validates a user-entered remote Streamable HTTP endpoint URL.
  static String? validateEndpointUrl(
    String raw, {
    RemoteMcpAuthMode? authMode,
    String? authQueryParamName,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '请输入远程 MCP 服务地址。';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return '请输入有效的服务地址（例如 https://example.com/mcp）。';
    }
    if (uri.userInfo.isNotEmpty) {
      return '请不要在地址中包含账号密码，改用下方认证配置。';
    }
    if (uri.hasFragment) {
      return '服务地址不能包含 # 片段。';
    }
    if (authMode == RemoteMcpAuthMode.queryParam && uri.hasQuery) {
      final normalizedParam = authQueryParamName?.trim().toLowerCase();
      for (final key in uri.queryParametersAll.keys) {
        final normalizedKey = key.trim().toLowerCase();
        if (normalizedKey.isEmpty) continue;
        if (normalizedKey == normalizedParam ||
            _sensitiveQueryParamNames.contains(normalizedKey)) {
          return '请不要在服务地址中直接携带密钥参数，请将密钥填在下方认证输入框。';
        }
      }
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final isLoopback = host == 'localhost' || host == '127.0.0.1' || host == '::1';
    if (scheme == 'https') return null;
    if (scheme == 'http' && isLoopback) return null;
    return '远程服务请使用 https://（仅本机 localhost / 127.0.0.1 允许 http://）。';
  }

  /// Validates a custom authentication header name.
  static String? validateAuthHeaderName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '请输入自定义请求头名称（例如 X-API-Key）。';
    }
    if (trimmed.length > 64 || !_headerNamePattern.hasMatch(trimmed)) {
      return '请求头名称只能包含字母、数字和连字符。';
    }
    if (_reservedHeaderNames.contains(trimmed.toLowerCase())) {
      return '该请求头由协议保留，不能用作自定义认证头。';
    }
    return null;
  }

  /// Validates a query-parameter authentication key name (`^[A-Za-z0-9_.-]{1,32}$`).
  static String? validateAuthQueryParamName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '请输入查询参数名（例如 key 或 ak）。';
    }
    if (!_queryParamNamePattern.hasMatch(trimmed)) {
      return '查询参数名只能包含 1–32 位字母、数字、下划线、点或连字符。';
    }
    return null;
  }

  static final RegExp _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

  /// Validates an authentication token or header value against HTTP header
  /// injection (rejects CR/LF and other ASCII control characters).
  static String? validateAuthSecret(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '请输入认证令牌或密钥。';
    }
    if (_controlCharPattern.hasMatch(trimmed)) {
      return '认证令牌不能包含换行符或控制字符。';
    }
    return null;
  }

  RemoteMcpServerConfig copyWith({
    String? id,
    String? name,
    String? endpointUrl,
    RemoteMcpAuthMode? authMode,
    String? authHeaderName,
    bool clearAuthHeaderName = false,
    String? authQueryParamName,
    bool clearAuthQueryParamName = false,
    String? authSecret,
    bool clearAuthSecret = false,
    bool? connected,
    String? connectionRevision,
    bool clearConnectionRevision = false,
    List<RemoteMcpToolDescriptor>? discoveredTools,
    DateTime? lastVerifiedAt,
    bool clearLastVerifiedAt = false,
  }) {
    return RemoteMcpServerConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      endpointUrl: endpointUrl ?? this.endpointUrl,
      authMode: authMode ?? this.authMode,
      authHeaderName: clearAuthHeaderName
          ? null
          : (authHeaderName ?? this.authHeaderName),
      authQueryParamName: clearAuthQueryParamName
          ? null
          : (authQueryParamName ?? this.authQueryParamName),
      authSecret: clearAuthSecret ? null : (authSecret ?? this.authSecret),
      connected: connected ?? this.connected,
      connectionRevision: clearConnectionRevision
          ? null
          : (connectionRevision ?? this.connectionRevision),
      discoveredTools: discoveredTools ?? this.discoveredTools,
      lastVerifiedAt: clearLastVerifiedAt
          ? null
          : (lastVerifiedAt ?? this.lastVerifiedAt),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'endpointUrl': endpointUrl,
        'authMode': authMode.name,
        if (authHeaderName != null && authHeaderName!.trim().isNotEmpty)
          'authHeaderName': authHeaderName,
        if (authQueryParamName != null && authQueryParamName!.trim().isNotEmpty)
          'authQueryParamName': authQueryParamName,
        if (authSecret != null && authSecret!.trim().isNotEmpty)
          'authSecret': authSecret,
        'connected': connected,
        if (connectionRevision != null && connectionRevision!.trim().isNotEmpty)
          'connectionRevision': connectionRevision,
        'discoveredTools':
            discoveredTools.map((tool) => tool.toJson()).toList(growable: false),
        if (lastVerifiedAt != null)
          'lastVerifiedAt': lastVerifiedAt!.toUtc().toIso8601String(),
      };

  static RemoteMcpServerConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final endpointUrl = raw['endpointUrl'];
    if (id is! String ||
        id.trim().isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        endpointUrl is! String ||
        endpointUrl.trim().isEmpty) {
      return null;
    }
    final rawTools = raw['discoveredTools'];
    final tools = rawTools is List
        ? rawTools
            .map(RemoteMcpToolDescriptor.fromJson)
            .whereType<RemoteMcpToolDescriptor>()
            .toList(growable: false)
        : const <RemoteMcpToolDescriptor>[];
    final rawHeaderName = raw['authHeaderName'];
    final rawQueryParamName = raw['authQueryParamName'];
    final rawSecret = raw['authSecret'];
    final rawRevision = raw['connectionRevision'];
    final rawVerifiedAt = raw['lastVerifiedAt'];
    return RemoteMcpServerConfig(
      id: id.trim(),
      name: name.trim(),
      endpointUrl: endpointUrl.trim(),
      authMode: RemoteMcpAuthMode.fromName(raw['authMode']),
      authHeaderName:
          rawHeaderName is String && rawHeaderName.trim().isNotEmpty
              ? rawHeaderName.trim()
              : null,
      authQueryParamName:
          rawQueryParamName is String && rawQueryParamName.trim().isNotEmpty
              ? rawQueryParamName.trim()
              : null,
      authSecret: rawSecret is String && rawSecret.trim().isNotEmpty
          ? rawSecret
          : null,
      connected: raw['connected'] == true,
      connectionRevision:
          rawRevision is String && rawRevision.trim().isNotEmpty
              ? rawRevision.trim()
              : null,
      discoveredTools: tools,
      lastVerifiedAt: rawVerifiedAt is String
          ? DateTime.tryParse(rawVerifiedAt)
          : null,
    );
  }

  @override
  String toString() =>
      'RemoteMcpServerConfig(id: $id, name: $name, origin: $originPreview, '
      'authMode: ${authMode.name}, connected: $isConnected, '
      'tools: ${discoveredTools.length})';

  static String _compactSlug(String raw, {required int maxLength}) {
    final normalized = raw
        .toLowerCase()
        .replaceAll(_slugStripPattern, '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (normalized.isEmpty) return 'tool';
    if (normalized.length <= maxLength) return normalized;
    return normalized.substring(0, maxLength);
  }
}

/// Sanitizes an arbitrary MCP tool JSON Schema into a bounded JSON-safe object
/// schema suitable for OpenAI / Anthropic tool declarations.
Map<String, dynamic> sanitizeMcpInputSchema(Object? raw) {
  final map = _sanitizeJsonMap(raw, depth: 0);
  if (map == null) {
    return const <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    };
  }
  final result = Map<String, dynamic>.from(map);
  result.remove(r'$schema');
  result.remove(r'$id');
  result['type'] = 'object';
  final properties = result['properties'];
  if (properties is! Map<String, dynamic>) {
    result['properties'] = <String, dynamic>{};
  }
  final required = result['required'];
  if (required is List) {
    result['required'] = required.whereType<String>().toList(growable: false);
  }
  return result;
}

Map<String, dynamic>? _sanitizeJsonMap(Object? raw, {required int depth}) {
  if (raw is! Map || depth > 8) return null;
  final out = <String, dynamic>{};
  var count = 0;
  for (final entry in raw.entries) {
    if (count >= 64) break;
    if (entry.key is! String) continue;
    final sanitized = _sanitizeJsonValue(entry.value, depth: depth + 1);
    if (sanitized != _dropValue) {
      out[entry.key as String] = sanitized;
      count++;
    }
  }
  return out;
}

Object? _sanitizeJsonValue(Object? raw, {required int depth}) {
  if (depth > 8) return _dropValue;
  if (raw == null || raw is bool || raw is num) return raw;
  if (raw is String) {
    if (raw.length <= 1024) return raw;
    return raw.substring(0, 1024);
  }
  if (raw is List) {
    final items = <dynamic>[];
    for (final item in raw.take(64)) {
      final sanitized = _sanitizeJsonValue(item, depth: depth + 1);
      if (sanitized != _dropValue) items.add(sanitized);
    }
    return items;
  }
  if (raw is Map) {
    return _sanitizeJsonMap(raw, depth: depth) ?? _dropValue;
  }
  return _dropValue;
}

const Object _dropValue = Object();
