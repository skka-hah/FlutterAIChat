import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../models/mcp/remote_mcp_server.dart';
import '../../repositories/app_settings_repository.dart';
import '../../tools/handlers/remote_mcp_tool_handler.dart';
import '../../utils/serial_operations.dart';
import 'remote_mcp_client.dart';

typedef RemoteMcpClientFactory = RemoteMcpClient Function({
  required Uri endpoint,
  required Map<String, String> authHeaders,
});

typedef RemoteMcpClientConfigFactory = RemoteMcpClient Function({
  required Uri endpoint,
  required Map<String, String> authHeaders,
  required Map<String, String> authQueryParams,
});

/// Manages user-configured remote Streamable HTTP MCP servers, connection
/// revisions, in-flight cancellation, and dynamic tool handler creation.
class RemoteMcpManager extends ChangeNotifier {
  RemoteMcpManager({
    required AppSettingsRepository settings,
    RemoteMcpClientFactory? createClient,
    RemoteMcpClientConfigFactory? createClientWithAuth,
    DateTime Function()? nowProvider,
  })  : _settings = settings,
        _createClient = createClientWithAuth ??
            (createClient != null
                ? ({
                    required Uri endpoint,
                    required Map<String, String> authHeaders,
                    required Map<String, String> authQueryParams,
                  }) =>
                    createClient(
                      endpoint: endpoint,
                      authHeaders: authHeaders,
                    )
                : _defaultClientFactory),
        _now = nowProvider ?? DateTime.now {
    _servers = List<RemoteMcpServerConfig>.unmodifiable(
      _settings.getRemoteMcpServersSync(),
    );
  }

  static RemoteMcpClient _defaultClientFactory({
    required Uri endpoint,
    required Map<String, String> authHeaders,
    required Map<String, String> authQueryParams,
  }) =>
      RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        authQueryParams: authQueryParams,
      );

  static const _revoked = RemoteMcpException(
    'mcp_revoked',
    'The remote MCP connection is disconnected or changed.',
  );

  final AppSettingsRepository _settings;
  final RemoteMcpClientConfigFactory _createClient;
  final DateTime Function() _now;
  final _writes = SerialOperations();
  final _generations = <String, int>{};
  final _activeClients = <String, Set<_TrackedMcpClient>>{};
  final _pendingToolEnabled = <(String, String), bool>{};
  final _busyCounts = <String, int>{};
  final _cancellationRelays = Expando<_CancellationRelay>();

  List<RemoteMcpServerConfig> _servers = const <RemoteMcpServerConfig>[];
  bool _disposed = false;

  /// Current saved remote MCP server list.
  List<RemoteMcpServerConfig> get servers => _servers;

  /// Connected servers with at least one enabled discovered tool.
  List<RemoteMcpServerConfig> get connectedServers => _servers
      .where((server) => server.isConnected && server.enabledTools.isNotEmpty)
      .toList(growable: false);

  /// Whether a server currently has an ongoing connect/disconnect transition.
  bool isBusy(String serverId) => (_busyCounts[serverId] ?? 0) > 0;

  /// Finds a configured server by ID.
  RemoteMcpServerConfig? findServer(String serverId) {
    for (final server in _servers) {
      if (server.id == serverId) return server;
    }
    return null;
  }

  /// Current permission generation for one server.
  int generationFor(String serverId) => _generations[serverId] ?? 0;

  /// Builds dynamic tool handlers bound to the current turn owner and each
  /// connected server's active connection revision.
  List<RemoteMcpToolHandler> buildToolHandlers({
    bool Function()? ownerActive,
    Future<void>? ownerCancellation,
  }) {
    if (_disposed) return const <RemoteMcpToolHandler>[];
    final handlers = <RemoteMcpToolHandler>[];
    final usedNames = <String>{};
    for (final server in connectedServers) {
      final revision = server.connectionRevision;
      if (revision == null || revision.isEmpty) continue;
      final generation = generationFor(server.id);
      for (final tool in server.enabledTools) {
        final runtimeName = server.runtimeToolNameFor(tool.name);
        if (!usedNames.add(runtimeName)) continue;
        handlers.add(
          RemoteMcpToolHandler(
            manager: this,
            server: server,
            descriptor: tool,
            runtimeToolName: runtimeName,
            boundRevision: revision,
            boundGeneration: generation,
            ownerActive: ownerActive,
            ownerCancellation: ownerCancellation,
          ),
        );
      }
    }
    return List<RemoteMcpToolHandler>.unmodifiable(handlers);
  }

  /// Checks whether one bound MCP tool handler is still authorized to run.
  bool isToolAuthorized({
    required String serverId,
    required String remoteToolName,
    required String expectedRevision,
    required int expectedGeneration,
    bool Function()? ownerActive,
  }) {
    if (_disposed) return false;
    if (ownerActive?.call() == false) return false;
    if (generationFor(serverId) != expectedGeneration) return false;
    final server = findServer(serverId);
    if (server == null ||
        !server.isConnected ||
        server.connectionRevision != expectedRevision) {
      return false;
    }
    final pendingEnabled = _pendingToolEnabled[(serverId, remoteToolName)];
    if (pendingEnabled != null) {
      return pendingEnabled;
    }
    for (final tool in server.discoveredTools) {
      if (tool.name == remoteToolName) {
        return tool.enabled;
      }
    }
    return false;
  }

  /// Validates, handshakes, discovers tools, and persists a new or edited server.
  Future<RemoteMcpServerConfig> saveAndConnectServer({
    String? existingId,
    required String name,
    required String endpointUrl,
    required RemoteMcpAuthMode authMode,
    String? authHeaderName,
    String? authQueryParamName,
    String? authSecret,
    bool keepExistingSecret = false,
  }) async {
    if (_disposed) throw _revoked;
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const RemoteMcpException('mcp_invalid_name', '请输入服务名称。');
    }
    String? resolvedHeaderName;
    if (authMode == RemoteMcpAuthMode.customHeader) {
      final headerError =
          RemoteMcpServerConfig.validateAuthHeaderName(authHeaderName ?? '');
      if (headerError != null) {
        throw RemoteMcpException('mcp_invalid_header', headerError);
      }
      resolvedHeaderName = authHeaderName!.trim();
    }
    String? resolvedQueryParamName;
    if (authMode == RemoteMcpAuthMode.queryParam) {
      final queryParamError = RemoteMcpServerConfig.validateAuthQueryParamName(
        authQueryParamName ?? '',
      );
      if (queryParamError != null) {
        throw RemoteMcpException('mcp_invalid_query_param', queryParamError);
      }
      resolvedQueryParamName = authQueryParamName!.trim();
    }
    final urlError = RemoteMcpServerConfig.validateEndpointUrl(
      endpointUrl,
      authMode: authMode,
      authQueryParamName: resolvedQueryParamName,
    );
    if (urlError != null) {
      throw RemoteMcpException('mcp_invalid_url', urlError);
    }

    final existing = existingId == null ? null : findServer(existingId);
    final serverId = existing?.id ?? _generateId('mcp');
    final candidateOrigin = RemoteMcpServerConfig.originPreviewForUrl(endpointUrl);
    final sameOriginAndAuth = existing != null &&
        existing.authMode == authMode &&
        existing.originPreview == candidateOrigin;
    String? resolvedSecret;
    if (authMode != RemoteMcpAuthMode.none) {
      final enteredSecret = authSecret?.trim() ?? '';
      if (enteredSecret.isNotEmpty) {
        final secretError =
            RemoteMcpServerConfig.validateAuthSecret(enteredSecret);
        if (secretError != null) {
          throw RemoteMcpException('mcp_invalid_secret', secretError);
        }
        resolvedSecret = enteredSecret;
      } else if (keepExistingSecret && sameOriginAndAuth) {
        resolvedSecret = existing.authSecret;
      }
      if (resolvedSecret == null || resolvedSecret.isEmpty) {
        throw const RemoteMcpException('mcp_missing_secret', '请输入认证令牌或密钥。');
      }
    }

    final candidate = RemoteMcpServerConfig(
      id: serverId,
      name: trimmedName,
      endpointUrl: endpointUrl.trim(),
      authMode: authMode,
      authHeaderName: resolvedHeaderName,
      authQueryParamName: resolvedQueryParamName,
      authSecret: resolvedSecret,
      connected: false,
      discoveredTools: existing?.discoveredTools ?? const [],
    );

    final generation = _bumpGeneration(serverId);
    _abortServerClients(serverId);
    _setBusy(serverId, true);
    final client = _createClient(
      endpoint: Uri.parse(candidate.endpointUrl),
      authHeaders: candidate.buildAuthHeaders(),
      authQueryParams: candidate.buildAuthQueryParams(),
    );
    final tracked = _trackClient(serverId, client);
    bool active() => !_disposed && generationFor(serverId) == generation;
    try {
      final discovered = await client.discoverTools(active: () async => active());
      final previousEnabled = <String, bool>{
        for (final tool in existing?.discoveredTools ?? const <RemoteMcpToolDescriptor>[])
          tool.name: tool.enabled,
      };
      final mergedTools = discovered
          .map((tool) => tool.copyWith(
                enabled: previousEnabled[tool.name] ?? true,
              ))
          .toList(growable: false);
      final connectedConfig = candidate.copyWith(
        connected: true,
        connectionRevision: _generateRevision(),
        discoveredTools: mergedTools,
        lastVerifiedAt: _now().toUtc(),
      );
      await _writes.run(() async {
        if (!active()) throw _revoked;
        final next = List<RemoteMcpServerConfig>.from(_servers);
        final index = next.indexWhere((item) => item.id == serverId);
        if (index >= 0) {
          next[index] = connectedConfig;
        } else {
          next.add(connectedConfig);
        }
        await _persist(next);
      });
      return connectedConfig;
    } finally {
      _untrackClient(serverId, tracked);
      client.close();
      _setBusy(serverId, false);
    }
  }

  /// Reconnects an existing saved server and refreshes its discovered tools.
  Future<RemoteMcpServerConfig> connectServer(String serverId) async {
    final existing = findServer(serverId);
    if (existing == null) {
      throw const RemoteMcpException('mcp_not_found', '找不到该 MCP 服务。');
    }
    return saveAndConnectServer(
      existingId: existing.id,
      name: existing.name,
      endpointUrl: existing.endpointUrl,
      authMode: existing.authMode,
      authHeaderName: existing.authHeaderName,
      authQueryParamName: existing.authQueryParamName,
      keepExistingSecret: true,
    );
  }

  /// Immediately disconnects a server, revoking active and future tool calls.
  Future<void> disconnectServer(String serverId) async {
    if (_disposed) return;
    _bumpGeneration(serverId);
    _abortServerClients(serverId);
    _setBusy(serverId, true);
    try {
      await _writes.run(() async {
        final index = _servers.indexWhere((item) => item.id == serverId);
        if (index < 0) return;
        final next = List<RemoteMcpServerConfig>.from(_servers);
        next[index] = next[index].copyWith(
          connected: false,
          clearConnectionRevision: true,
        );
        await _persist(next);
      });
    } finally {
      _setBusy(serverId, false);
    }
  }

  /// Enables or disables a single discovered tool on a server.
  Future<void> setToolEnabled(
    String serverId,
    String remoteToolName,
    bool enabled,
  ) async {
    if (_disposed) return;
    final key = (serverId, remoteToolName);
    _pendingToolEnabled[key] = enabled;
    if (!enabled) {
      _abortToolClients(serverId, remoteToolName);
    }
    try {
      await _writes.run(() async {
        final index = _servers.indexWhere((item) => item.id == serverId);
        if (index < 0) return;
        final server = _servers[index];
        var changed = false;
        final updatedTools = server.discoveredTools.map((tool) {
          if (tool.name != remoteToolName) return tool;
          if (tool.enabled == enabled) return tool;
          changed = true;
          return tool.copyWith(enabled: enabled);
        }).toList(growable: false);
        if (!changed) return;
        final next = List<RemoteMcpServerConfig>.from(_servers);
        next[index] = server.copyWith(discoveredTools: updatedTools);
        await _persist(next);
      });
    } finally {
      if (_pendingToolEnabled[key] == enabled) {
        _pendingToolEnabled.remove(key);
      }
    }
  }

  /// Deletes a saved server, immediately revoking any in-flight operations.
  Future<void> deleteServer(String serverId) async {
    if (_disposed) return;
    _bumpGeneration(serverId);
    _abortServerClients(serverId);
    _setBusy(serverId, true);
    try {
      await _writes.run(() async {
        final next = _servers
            .where((item) => item.id != serverId)
            .toList(growable: false);
        await _persist(next);
      });
    } finally {
      _setBusy(serverId, false);
    }
  }

  /// Executes one tool call strictly bound to the turn's server revision.
  Future<RemoteMcpCallOutcome> callTool({
    required String serverId,
    required String remoteToolName,
    required Map<String, dynamic> arguments,
    required String expectedRevision,
    required int expectedGeneration,
    bool Function()? ownerActive,
    Future<void>? ownerCancellation,
  }) async {
    bool authorized() => isToolAuthorized(
          serverId: serverId,
          remoteToolName: remoteToolName,
          expectedRevision: expectedRevision,
          expectedGeneration: expectedGeneration,
          ownerActive: ownerActive,
        );
    if (!authorized()) throw _revoked;
    final server = findServer(serverId);
    if (server == null) throw _revoked;
    final client = _createClient(
      endpoint: Uri.parse(server.endpointUrl),
      authHeaders: server.buildAuthHeaders(),
      authQueryParams: server.buildAuthQueryParams(),
    );
    final tracked = _trackClient(
      serverId,
      client,
      remoteToolName: remoteToolName,
    );
    final detachCancellation =
        _attachCancellation(ownerCancellation, client.close);
    try {
      final outcome = await client.callTool(
        toolName: remoteToolName,
        arguments: arguments,
        active: () async => authorized(),
      );
      if (!authorized()) throw _revoked;
      return outcome;
    } finally {
      detachCancellation();
      _untrackClient(serverId, tracked);
      client.close();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final serverId in _activeClients.keys.toList(growable: false)) {
      _bumpGeneration(serverId);
      _abortServerClients(serverId);
    }
    super.dispose();
  }

  Future<void> _persist(List<RemoteMcpServerConfig> next) async {
    await _settings.saveRemoteMcpServers(next);
    if (_disposed) return;
    _servers = List<RemoteMcpServerConfig>.unmodifiable(next);
    notifyListeners();
  }

  int _bumpGeneration(String serverId) {
    final next = (_generations[serverId] ?? 0) + 1;
    _generations[serverId] = next;
    return next;
  }

  _TrackedMcpClient _trackClient(
    String serverId,
    RemoteMcpClient client, {
    String? remoteToolName,
  }) {
    final tracked = _TrackedMcpClient(client, remoteToolName: remoteToolName);
    (_activeClients[serverId] ??= <_TrackedMcpClient>{}).add(tracked);
    return tracked;
  }

  void _untrackClient(String serverId, _TrackedMcpClient tracked) {
    final set = _activeClients[serverId];
    if (set == null) return;
    set.remove(tracked);
    if (set.isEmpty) _activeClients.remove(serverId);
  }

  void _abortServerClients(String serverId) {
    final set = _activeClients.remove(serverId);
    if (set == null) return;
    for (final tracked in set) {
      tracked.client.close();
    }
  }

  void _abortToolClients(String serverId, String remoteToolName) {
    final set = _activeClients[serverId];
    if (set == null) return;
    final matching = set
        .where((tracked) => tracked.remoteToolName == remoteToolName)
        .toList(growable: false);
    for (final tracked in matching) {
      set.remove(tracked);
      tracked.client.close();
    }
    if (set.isEmpty) _activeClients.remove(serverId);
  }

  void Function() _attachCancellation(
    Future<void>? cancellation,
    void Function() onCancel,
  ) {
    if (cancellation == null) return () {};
    var relay = _cancellationRelays[cancellation];
    if (relay == null) {
      relay = _CancellationRelay(cancellation);
      _cancellationRelays[cancellation] = relay;
    }
    return relay.add(onCancel);
  }

  void _setBusy(String serverId, bool busy) {
    if (_disposed) return;
    final previous = _busyCounts[serverId] ?? 0;
    final next = busy ? previous + 1 : (previous > 0 ? previous - 1 : 0);
    if (next == 0) {
      _busyCounts.remove(serverId);
    } else {
      _busyCounts[serverId] = next;
    }
    if ((previous > 0) != (next > 0)) notifyListeners();
  }

  static String _generateRevision() {
    final random = Random.secure();
    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static String _generateId(String prefix) {
    final random = Random.secure();
    final hex = List<String>.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return '${prefix}_$hex';
  }
}

class _TrackedMcpClient {
  const _TrackedMcpClient(this.client, {this.remoteToolName});

  final RemoteMcpClient client;
  final String? remoteToolName;
}

class _CancellationRelay {
  _CancellationRelay(Future<void> trigger) {
    unawaited(trigger.whenComplete(_fire));
  }

  final Set<void Function()> _listeners = <void Function()>{};
  bool _fired = false;

  void Function() add(void Function() listener) {
    if (_fired) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  void _fire() {
    if (_fired) return;
    _fired = true;
    final snapshot = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in snapshot) {
      listener();
    }
  }
}
