import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_turn.dart';
import '../utils/logger.dart';
import 'chat_dependency_providers.dart';

/// Local notifications are only available through the native mobile hosts.
bool get supportsTaskNotifications =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// One app-wide permission preference and notification channel.
final taskNotificationsProvider =
    StateNotifierProvider<TaskNotifications, bool>((ref) {
  SharedPreferences? settings;
  try {
    settings = ref.watch(sharedPreferencesProvider);
  } on UnimplementedError {
    // Bootstrap has not supplied platform preferences yet.
  }
  return TaskNotifications(settings);
});

/// Only an opaque group ID and a status code ever cross the channel.
class TaskNotifications extends StateNotifier<bool> {
  TaskNotifications(this._settings,
      {MethodChannel channel =
          const MethodChannel('ai_chat/task_notifications')})
      : _channel = channel,
        super(_settings?.getBool(_key) ?? false);

  static const _key = 'chat.backgroundTaskNotifications';
  final SharedPreferences? _settings;
  final MethodChannel _channel;
  bool _listening = false;
  bool _changing = false;

  /// Ask the OS only as a result of the user toggling notifications on.
  Future<bool> enable(bool enabled) async {
    final settings = _settings;
    if (_changing || !supportsTaskNotifications || settings == null) {
      return false;
    }
    _changing = true;
    try {
      if (enabled && await _channel.invokeMethod<bool>('authorize') != true) {
        return false;
      }
      if (!mounted || !await settings.setBool(_key, enabled)) return false;
      if (!mounted) return false;
      state = enabled;
      if (!enabled) await _channel.invokeMethod<void>('clear');
      return true;
    } catch (_) {
      Logger.w('TaskNotifications', 'Could not update notification preference');
      return false;
    } finally {
      _changing = false;
    }
  }

  /// Foreground updates, interruptions, errors and unpersisted runs are silent.
  Future<void> report(int groupId, ChatTurnStatus status,
      {AppLifecycleState? lifecycle}) async {
    if (!state || !supportsTaskNotifications) return;
    final visibility = lifecycle ?? WidgetsBinding.instance.lifecycleState;
    if (visibility != AppLifecycleState.paused &&
        visibility != AppLifecycleState.hidden) {
      return;
    }
    final kind = switch (status) {
      ChatTurnStatus.completed => 'completed',
      ChatTurnStatus.awaitingToolConfirmation => 'confirmation',
      ChatTurnStatus.awaitingUserInteraction => 'question',
      _ => null,
    };
    if (kind == null) return;
    try {
      await _channel.invokeMethod<void>('show', {
        'groupId': groupId,
        'kind': kind,
      });
    } catch (_) {
      Logger.w('TaskNotifications', 'Could not post task notification');
    }
  }

  /// Process both cold-start and warm taps after the chat catalog is ready.
  Future<void> listenForTaps(Future<void> Function(int) open) async {
    if (!supportsTaskNotifications || _settings == null) return;
    Future<void> consume() async {
      try {
        final id = await _channel.invokeMethod<int>('takeOpen');
        if (mounted && state && id != null && id > 0) await open(id);
      } on MissingPluginException {
        // A platform build without the optional native bridge stays silent.
      } catch (_) {
        Logger.w('TaskNotifications', 'Cannot open the requested conversation');
      }
    }

    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') await consume();
    });
    await consume();
  }

  @override
  void dispose() {
    if (_listening) _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
