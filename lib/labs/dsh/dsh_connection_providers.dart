import 'dart:async';

import 'package:ai_chat/labs/dsh/dsh_session_backend.dart';
import 'package:ai_chat/labs/dsh/dsh_endpoint_policy.dart';
import 'package:ai_chat/labs/dsh/gateway_transport.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const dshBackendId = 'dsh';

/// Debug connection supplied at runtime. The launch token is held in memory.
class DshDebugConnection {
  DshDebugConnection._(this.origin, this._token, this.hostIdentity,
      {this.isEmbedded = false, this.usedFallback = false, String? runId})
      : _runId = runId;

  /// Parses the launch URL supplied by the owner of the DSH host.
  factory DshDebugConnection.fromLaunchUrl(String launchUrl) {
    final uri = Uri.tryParse(launchUrl.trim());
    if (uri == null ||
        !isAllowedDshOrigin(uri) ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('Invalid DSH launch URL');
    }
    final tokens = uri.queryParametersAll['token'];
    if (tokens == null || tokens.length != 1 || tokens.single.isEmpty) {
      throw const FormatException('Missing DSH launch token');
    }
    return DshDebugConnection._(
        Uri.parse(uri.origin), tokens.single, uri.origin);
  }

  final Uri origin;
  final String _token;

  /// Identity stored in DSH session bindings. Embedded ports can change.
  final String hostIdentity;

  /// Whether the current App process owns the Gateway.
  final bool isEmbedded;

  /// The previous verified runtime was started after an upgrade failed.
  final bool usedFallback;
  final String? _runId;

  /// Whether applying these settings can keep the current connection.
  bool matches(DshDebugConnection? other) =>
      origin == other?.origin &&
      _token == other?._token &&
      hostIdentity == other?.hostIdentity;
}

const _androidHost = MethodChannel('ai_chat/dsh_android_host');

/// The installed product may support remote sessions without a local runtime.
enum DshHostStatus { ready, missing, unsupported, invalid }

/// Only the Labs settings section probes the native host.
final dshAndroidHostStatusProvider = FutureProvider<DshHostStatus>((ref) async {
  if (defaultTargetPlatform != TargetPlatform.android) {
    return DshHostStatus.unsupported;
  }
  try {
    final name = await _androidHost.invokeMethod<String>('status');
    return DshHostStatus.values.asNameMap()[name] ?? DshHostStatus.invalid;
  } on MissingPluginException {
    return DshHostStatus.unsupported;
  } on PlatformException {
    return DshHostStatus.invalid;
  }
});

/// Starts or reuses the Android host and validates its loopback endpoint.
Future<DshDebugConnection> startAndroidDshHost(String apiKey) async {
  final Map<String, String>? response;
  try {
    response = await _androidHost.invokeMapMethod<String, String>(
      'start',
      {'apiKey': apiKey.trim()},
    );
  } on PlatformException catch (error) {
    const known = {
      'runtime_unavailable',
      'runtime_install_failed',
      'runtime_policy_invalid',
      'home_prepare_failed',
      'preset_invalid',
      'preset_cleartext_blocked',
      'preset_connect_failed',
      'preset_rpc_failed',
      'preset_transport_failed',
      'startup_timeout',
      'startup_failed',
      'stop_timeout',
    };
    Logger.trace('DshHost', 'host.start.failed', data: {
      'reason': known.contains(error.code) ? error.code : 'unknown',
    });
    rethrow;
  }
  Logger.trace('DshHost', 'host.start.ready', data: {
    if (response?['fallback'] == 'true') 'fallback': true,
    if (response?['fallbackReason'] case final reason?
        when const {
          'runtime_unavailable',
          'runtime_install_failed',
          'runtime_policy_invalid',
          'home_prepare_failed',
          'preset_invalid',
          'preset_cleartext_blocked',
          'preset_connect_failed',
          'preset_rpc_failed',
          'preset_transport_failed',
          'startup_timeout',
          'startup_failed',
        }.contains(reason))
      'fallbackReason': reason,
    if (int.tryParse(response?['installMs'] ?? '') case final ms?)
      'installMs': ms,
    if (int.tryParse(response?['gatewayMs'] ?? '') case final ms?)
      'gatewayMs': ms,
  });
  final connection =
      DshDebugConnection.fromLaunchUrl(response?['launchUrl'] ?? '');
  final hostId = response?['hostId'];
  final runId = response?['runId'];
  if (connection.origin.scheme != 'http' ||
      connection.origin.host != '127.0.0.1' ||
      hostId == null ||
      hostId.isEmpty ||
      runId == null ||
      runId.isEmpty) {
    throw const FormatException('Invalid embedded DSH endpoint');
  }
  return DshDebugConnection._(
    connection.origin,
    connection._token,
    'android-dsh:$hostId',
    isEmbedded: true,
    usedFallback: response?['fallback'] == 'true',
    runId: runId,
  );
}

/// Stops the App-owned Gateway without removing its session data.
Future<void> stopAndroidDshHost() => _androidHost.invokeMethod<void>('stop');

/// DSH credentials are encrypted by the Labs Android host.
class DshSettingsRepository {
  DshSettingsRepository(this._preferences);
  final SharedPreferences _preferences;
  static const _key = 'dsh.api_key';

  /// Moves an existing preference to the keystore before removing it.
  Future<String> getDshApiKey() async {
    final current =
        await _androidHost.invokeMethod<String>('readCredential') ?? '';
    final legacy = _preferences.getString(_key) ?? '';
    if (legacy.isEmpty) return current;
    if (current.isEmpty) {
      await _androidHost.invokeMethod<void>('writeCredential', legacy);
    }
    if (!await _preferences.remove(_key)) {
      throw StateError('credential_not_saved');
    }
    return current.isEmpty ? legacy : current;
  }

  /// Clearing the user override allows the host to use its own credential.
  Future<void> setDshApiKey(String apiKey) async {
    final value = apiKey.trim();
    // Preserve the legacy value if migration fails, and prevent resurrection
    // after a successful clear.
    if (value.isEmpty && _preferences.containsKey(_key)) await getDshApiKey();
    await _androidHost.invokeMethod<void>('writeCredential', value);
    if (_preferences.containsKey(_key) && !await _preferences.remove(_key)) {
      throw StateError('credential_not_saved');
    }
  }
}

/// Scoped to the Labs bootstrap container.
final dshSettingsRepositoryProvider = Provider<DshSettingsRepository>(
    (ref) => DshSettingsRepository(ref.watch(sharedPreferencesProvider)));

/// A new connection invalidates pending UI and stale presentation sinks.
final dshDebugConnectionProvider =
    NotifierProvider<DshConnectionController, DshDebugConnection?>(
        DshConnectionController.new);

/// Reports an unexpected exit until the user reconnects or restarts.
final dshHostExitedProvider = StateProvider<bool>((ref) => false);

/// Retires the previous host before accepting callbacks from a new connection.
class DshConnectionController extends Notifier<DshDebugConnection?> {
  String? _lastExitedRunId;

  @override
  DshDebugConnection? build() {
    _androidHost.setMethodCallHandler((call) async {
      if (call.method != 'hostExited' || call.arguments is! String) return;
      _lastExitedRunId = call.arguments as String;
      final current = state;
      if (current?.isEmbedded == true && _lastExitedRunId == current?._runId) {
        Logger.trace('DshHost', 'host.exited');
        replace(null);
        ref.read(dshHostExitedProvider.notifier).state = true;
      }
    });
    ref.onDispose(() => _androidHost.setMethodCallHandler(null));
    return null;
  }

  /// Disconnect with null. Reconnecting even to the same host starts a new generation.
  void replace(DshDebugConnection? next) {
    if (identical(state, next)) return;
    if (next?.isEmbedded == true && next?._runId == _lastExitedRunId) {
      ref.read(dshHostExitedProvider.notifier).state = true;
      return;
    }
    if (next != null) ref.read(dshHostExitedProvider.notifier).state = false;
    if (state != null) {
      final seenIds = <int>{};
      final current = ref.read(currentGroupProvider);
      final groups = [
        if (current != null) current,
        ...ref.read(groupsProvider),
      ];
      for (final group in groups) {
        final id = group.id;
        if (id == null ||
            group.backendId != dshBackendId ||
            !seenIds.add(id)) {
          continue;
        }
        ref
            .read(chatBackendPresentationGenerationProvider(id).notifier)
            .state++;
        final sink = RiverpodChatBackendPresentationSink(
            ref, chatBackendSessionFor(group));
        sink.setPendingInteractions(const []);
        sink.setStreamingPreview(const RuntimeStreamingPreviewState());
        sink.setExecutionState(ChatBackendExecutionState.idle);
        ref.invalidate(chatBackendHistoryCursorProvider(id));
      }
    }
    state = next;
  }
}

/// A host switch always requires a fresh explicit choice.
final dshDefaultForNewChatsProvider = StateProvider<bool>((ref) {
  ref.watch(dshDebugConnectionProvider);
  return false;
});

/// API key passed to the Android-hosted DSH process on startup.
final dshApiKeyProvider = FutureProvider<String>(
  (ref) => ref.watch(dshSettingsRepositoryProvider).getDshApiKey(),
);

final _dshConnectionProvider =
    Provider<({DshTransport transport, DshSessionBackend backend})?>((ref) {
  final config = ref.watch(dshDebugConnectionProvider);
  if (config == null) return null;
  final transport =
      DshGatewayTransport(origin: config.origin, token: config._token);
  final backend = DshSessionBackend(
    transport: transport,
    hostIdentity: config.hostIdentity,
  );
  ref.onDispose(() => unawaited(backend.close()));
  return (transport: transport, backend: backend);
});

/// The configured DSH implementation and its owned transport.
final dshSessionBackendProvider = Provider<DshSessionBackend?>((ref) {
  if (!ref.watch(dshVerifiedProvider)) return null;
  return ref.watch(_dshConnectionProvider)?.backend;
});

/// Validates the current Gateway configuration with a read-only call.
final dshConnectionVerificationProvider = FutureProvider<void>((ref) async {
  final config = ref.watch(dshDebugConnectionProvider);
  final connection = ref.watch(_dshConnectionProvider);
  if (connection == null) throw DshTransportFailure.unavailable;
  final result = await connection.transport.call('session/list', {
    '_request': <String, Object?>{},
  });
  if (result['items'] is! List) throw DshTransportFailure.invalidProtocol;
  if (config?.isEmbedded == true) {
    // Publish the candidate home only after the Gateway responds.
    await _androidHost.invokeMethod<void>('confirmRuntime', config!._runId);
  }
});

/// Loading with a cached value still requires a successful new verification.
final dshVerifiedProvider = Provider<bool>((ref) {
  if (ref.watch(dshDebugConnectionProvider) == null) return false;
  final check = ref.watch(dshConnectionVerificationProvider);
  return check is AsyncData<void> && !check.isLoading && !check.hasError;
});
