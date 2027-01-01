import 'dart:async';
import 'dart:math';

import '../../repositories/app_settings_repository.dart';
import '../../utils/serial_operations.dart';
import 'deep_wiki_mcp_client.dart';

/// User-controlled connection to a fixed, read-only public repository index.
class DeepWikiConnection {
  DeepWikiConnection({
    required AppSettingsRepository settings,
    DeepWikiMcpClient Function()? createClient,
  })  : _settings = settings,
        _createClient = createClient ?? DeepWikiMcpClient.new;

  static const _settingKey = 'mcp.deep_wiki.connection';
  static const _revoked = DeepWikiMcpException('deepwiki_revoked',
      'DeepWiki is disconnected or the connection changed.');

  final AppSettingsRepository _settings;
  final DeepWikiMcpClient Function() _createClient;
  final _writes = SerialOperations();
  final _clients = <DeepWikiMcpClient>{};
  final _cancellationRelays = Expando<_DeepWikiCancellationRelay>();
  int _generation = 0;
  bool _blocked = false;
  bool _disposed = false;

  /// Changes as soon as connection permission is replaced or withdrawn.
  int get generation => _generation;

  Future<String?> _savedRevision() async {
    final value = (await _settings.getAdditionalConfig())[_settingKey];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// Whether the user enabled this connection and it is available to new calls.
  Future<bool> isConnected() async =>
      !_blocked && !_disposed && await _savedRevision() != null && !_blocked;

  /// Verifies the fixed tool before saving the user's authorization.
  Future<void> connect() async {
    if (_disposed) throw _revoked;
    final generation = ++_generation;
    _blocked = true;
    _abortOperations();
    final client = _createClient();
    _clients.add(client);
    bool active() => !_disposed && generation == _generation;
    try {
      await client.verify(active: () async => active());
      await _writes.run(() async {
        if (!active()) throw _revoked;
        final random = Random.secure();
        final revision = List.generate(16,
                (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
            .join();
        await _settings.saveAdditionalConfigValue(
            key: _settingKey, value: revision);
        if (!active()) throw _revoked;
        _blocked = false;
      });
    } finally {
      _clients.remove(client);
      client.close();
    }
  }

  /// Blocks new work immediately and cancels any in-flight transport.
  Future<void> disconnect() {
    _generation++;
    _blocked = true;
    _abortOperations();
    return _writes.run(() =>
        _settings.saveAdditionalConfigValue(key: _settingKey, value: null));
  }

  /// Binds the lookup and its receipt to one connection revision.
  Future<String> readStructure(
    String repository, {
    bool Function()? ownerActive,
    Future<void>? ownerCancellation,
  }) async {
    final generation = _generation;
    bool locallyActive() =>
        !_blocked &&
        !_disposed &&
        generation == _generation &&
        (ownerActive?.call() ?? true);
    final revision = locallyActive() ? await _savedRevision() : null;
    if (revision == null || !locallyActive()) throw _revoked;
    Future<bool> active() async =>
        locallyActive() &&
        await _savedRevision() == revision &&
        locallyActive();
    final client = _createClient();
    _clients.add(client);
    final detachCancellation =
        _attachCancellation(ownerCancellation, client.close);
    try {
      final result = await client.readStructure(repository, active: active);
      if (!await active()) throw _revoked;
      return result;
    } finally {
      detachCancellation();
      _clients.remove(client);
      client.close();
    }
  }

  /// Releases session transports without discarding the saved preference.
  void close() {
    _disposed = true;
    _generation++;
    _abortOperations();
  }

  void _abortOperations() {
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  void Function() _attachCancellation(
    Future<void>? cancellation,
    void Function() onCancel,
  ) {
    if (cancellation == null) return () {};
    var relay = _cancellationRelays[cancellation];
    if (relay == null) {
      relay = _DeepWikiCancellationRelay(cancellation);
      _cancellationRelays[cancellation] = relay;
    }
    return relay.add(onCancel);
  }
}

class _DeepWikiCancellationRelay {
  _DeepWikiCancellationRelay(Future<void> trigger) {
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
