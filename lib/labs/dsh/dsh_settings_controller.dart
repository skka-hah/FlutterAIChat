import 'dart:async';

import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dsh_connection_providers.dart';

/// Host ownership is shared across the drawer, including hidden decisions.
final dshHostBusyProvider = Provider<bool>((ref) {
  final current = ref.watch(currentGroupProvider);
  final ids = {
    if (current?.backendId == dshBackendId) current?.id,
    for (final group in ref.watch(groupsProvider))
      if (group.backendId == dshBackendId) group.id,
  };
  return ids.any((id) =>
      ref.watch(chatSendStateForGroupProvider(id).select((state) =>
          state.phase != ChatSendPhase.idle || state.isGenerating)) ||
      (id != null &&
          ref.watch(chatBackendPendingInteractionsForSessionProvider(id)
              .select((pending) => pending.isNotEmpty))));
});

/// Host actions outlive their sheet and never store a token in UI state.
final dshSettingsControllerProvider =
    StateNotifierProvider<DshSettingsController, DshSettingsAction>(
        DshSettingsController.new);

/// Local operations separate from the gateway's read-only verification.
enum DshSettingsAction {
  idle,
  starting,
  stopping,
  saving,
  startFailed,
  stopFailed,
  saveFailed;

  /// Serializes taps even while the sheet is being closed and reopened.
  bool get pending => this == starting || this == stopping || this == saving;
}

/// Owns explicit UI actions, independently of the selected conversation.
class DshSettingsController extends StateNotifier<DshSettingsAction> {
  DshSettingsController(this._ref) : super(DshSettingsAction.idle);

  final Ref _ref;
  int _startAttempt = 0;

  DshDebugConnection? get _connection => _ref.read(dshDebugConnectionProvider);

  /// Persist only the embedded host key, independently of model credentials.
  Future<bool> saveKey(String value) async {
    if (state.pending) return false;
    state = DshSettingsAction.saving;
    try {
      await _ref.read(dshSettingsRepositoryProvider).setDshApiKey(value);
      if (!mounted) return false;
      _ref.invalidate(dshApiKeyProvider);
      state = DshSettingsAction.idle;
      return true;
    } catch (_) {
      if (mounted) state = DshSettingsAction.saveFailed;
      return false;
    }
  }

  /// Start only on an explicit tap. Never replace an existing remote host.
  Future<void> start() async {
    if (state.pending ||
        _connection != null ||
        _ref.read(dshAndroidHostStatusProvider).valueOrNull !=
            DshHostStatus.ready) {
      return;
    }
    final attempt = ++_startAttempt;
    state = DshSettingsAction.starting;
    final DshDebugConnection config;
    try {
      final key = await _ref.read(dshApiKeyProvider.future);
      if (!mounted || attempt != _startAttempt) {
        return;
      }
      config = await startAndroidDshHost(key);
    } on Exception {
      if (mounted && attempt == _startAttempt) {
        state = DshSettingsAction.startFailed;
      }
      return;
    }
    if (!mounted || attempt != _startAttempt) {
      unawaited(stopAndroidDshHost().catchError((Object _) {}));
      return;
    }
    state = DshSettingsAction.idle;
    await connect(config);
  }

  /// Cancels preparation without accepting a late startup response.
  Future<void> cancelStart() async {
    if (state != DshSettingsAction.starting) return;
    ++_startAttempt;
    state = DshSettingsAction.stopping;
    try {
      await stopAndroidDshHost();
      if (mounted) state = DshSettingsAction.idle;
    } on Exception {
      if (mounted) state = DshSettingsAction.stopFailed;
    }
  }

  /// A change of host always requires an explicit disconnect first.
  Future<void> connect(DshDebugConnection config) async {
    if (state.pending || _connection != null) return;
    state = DshSettingsAction.idle;
    _ref.read(dshDebugConnectionProvider.notifier).replace(config);
    if (!identical(_connection, config)) return;
    await _verifyAndRefresh(config);
  }

  /// Retry the configured endpoint without restarting the host.
  Future<void> retry() async {
    final config = _connection;
    if (state.pending || config == null) return;
    final previous = _ref.read(dshConnectionVerificationProvider);
    if (previous.isLoading || !previous.hasError) return;
    _ref.invalidate(dshConnectionVerificationProvider);
    await _verifyAndRefresh(config);
  }

  Future<void> _verifyAndRefresh(DshDebugConnection config) async {
    final elapsed = Stopwatch()..start();
    final attempt = _ref.read(dshConnectionVerificationProvider.future);
    try {
      await attempt;
    } catch (_) {
      Logger.trace('DshHost', 'gateway.verify.failed',
          data: {'elapsedMs': elapsed.elapsedMilliseconds});
      // The provider exposes the error. Never display a raw endpoint failure.
      return;
    }
    Logger.trace('DshHost', 'gateway.verify.ready',
        data: {'elapsedMs': elapsed.elapsedMilliseconds});
    if (!mounted ||
        !identical(config, _connection) ||
        !identical(
            attempt, _ref.read(dshConnectionVerificationProvider.future)) ||
        !_ref.read(dshVerifiedProvider)) {
      return;
    }
    final group = _ref.read(currentGroupProvider);
    if (group != null &&
        group.backendId == dshBackendId &&
        group.id != null &&
        _ref.read(chatSessionBackendRegistryProvider).availability(group) ==
            ChatBackendAvailability.ready) {
      await _ref.read(chatControllerProvider).loadMessages();
    }
  }

  /// Recheck all sessions at the point of action, even after a sheet rebuild.
  Future<void> disconnect() async {
    final config = _connection;
    if (state.pending || config == null || _ref.read(dshHostBusyProvider)) {
      return;
    }
    if (config.isEmbedded) {
      state = DshSettingsAction.stopping;
      try {
        await stopAndroidDshHost();
      } on Exception {
        if (mounted) state = DshSettingsAction.stopFailed;
        return;
      }
      if (!mounted) return;
    }
    state = DshSettingsAction.idle;
    if (identical(_connection, config)) {
      _ref.read(dshDebugConnectionProvider.notifier).replace(null);
    }
  }

  /// This change applies only when a new conversation is created.
  void useForNewChats(bool value) {
    if (state.pending || !_ref.read(dshVerifiedProvider)) return;
    _ref.read(dshDefaultForNewChatsProvider.notifier).state = value;
  }
}
