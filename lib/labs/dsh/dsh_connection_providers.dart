import 'dart:async';

import 'package:ai_chat/labs/dsh/dsh_session_backend.dart';
import 'package:ai_chat/labs/dsh/gateway_transport.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const dshBackendId = 'dsh';

/// Debug connection supplied at runtime. The launch token is held in memory.
class DshDebugConnection {
  DshDebugConnection._(this.origin, this._token, this.hostIdentity,
      {this.isEmbedded = false});

  /// Parses the launch URL supplied by the owner of the DSH host.
  factory DshDebugConnection.fromLaunchUrl(String launchUrl) {
    final uri = Uri.tryParse(launchUrl.trim());
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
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
  final response = await _androidHost.invokeMapMethod<String, String>(
    'start',
    {'apiKey': apiKey.trim()},
  );
  final connection =
      DshDebugConnection.fromLaunchUrl(response?['launchUrl'] ?? '');
  final hostId = response?['hostId'];
  if (connection.origin.scheme != 'http' ||
      connection.origin.host != '127.0.0.1' ||
      hostId == null ||
      hostId.isEmpty) {
    throw const FormatException('Invalid embedded DSH endpoint');
  }
  return DshDebugConnection._(
    connection.origin,
    connection._token,
    'android-dsh:$hostId',
    isEmbedded: true,
  );
}

/// Stops the App-owned Gateway without removing its session data.
Future<void> stopAndroidDshHost() => _androidHost.invokeMethod<void>('stop');

/// DSH credentials stay in the Labs app's private preferences.
class DshSettingsRepository {
  DshSettingsRepository(this._preferences);
  final SharedPreferences _preferences;
  static const _key = 'dsh.api_key';

  /// The gateway launch token is separate and never stored here.
  String getDshApiKey() => _preferences.getString(_key) ?? '';

  /// Clearing the user override allows the host to use its own credential.
  Future<void> setDshApiKey(String apiKey) async {
    final value = apiKey.trim();
    final saved = value.isEmpty
        ? await _preferences.remove(_key)
        : await _preferences.setString(_key, value);
    if (!saved) throw StateError('credential_not_saved');
  }
}

/// Scoped to the Labs bootstrap container.
final dshSettingsRepositoryProvider = Provider<DshSettingsRepository>(
    (ref) => DshSettingsRepository(ref.watch(sharedPreferencesProvider)));

/// A new connection invalidates pending UI and stale presentation sinks.
final dshDebugConnectionProvider =
    NotifierProvider<DshConnectionController, DshDebugConnection?>(
        DshConnectionController.new);

/// Retires the previous host before accepting callbacks from a new connection.
class DshConnectionController extends Notifier<DshDebugConnection?> {
  @override
  DshDebugConnection? build() => null;

  /// Disconnect with null. Reconnecting even to the same host starts a new generation.
  void replace(DshDebugConnection? next) {
    if (identical(state, next)) return;
    if (state != null) {
      for (final group in ref.read(groupsProvider)) {
        final id = group.id;
        if (id == null || group.backendId != dshBackendId) continue;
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
final dshApiKeyProvider = Provider<String>(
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
  final connection = ref.watch(_dshConnectionProvider);
  if (connection == null) throw DshTransportFailure.unavailable;
  final result = await connection.transport.call('session/list', {
    '_request': <String, Object?>{},
  });
  if (result['items'] is! List) throw DshTransportFailure.invalidProtocol;
});

/// Loading with a cached value still requires a successful new verification.
final dshVerifiedProvider = Provider<bool>((ref) {
  if (ref.watch(dshDebugConnectionProvider) == null) return false;
  final check = ref.watch(dshConnectionVerificationProvider);
  return check is AsyncData<void> && !check.isLoading && !check.hasError;
});
