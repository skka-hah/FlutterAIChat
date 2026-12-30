import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_turn.dart';
import '../storage/local_chat_history.dart';
import '../utils/logger.dart';
import '../utils/serial_operations.dart';
import 'chat_dependency_providers.dart';
import 'chat_reading_position_providers.dart';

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

/// The state the user will find when opening the notice's conversation.
enum InAppTaskNoticeKind {
  chatCompleted,
  chatFailed,
  personalTaskCompleted,
  awaitingConfirmation,
  awaitingAnswer;

  bool get requiresInput =>
      this == awaitingConfirmation || this == awaitingAnswer;

  /// The owning turn state required for the notice to remain actionable.
  ChatTurnStatus get expectedStatus => switch (this) {
        chatCompleted || personalTaskCompleted => ChatTurnStatus.completed,
        chatFailed => ChatTurnStatus.failed,
        awaitingConfirmation => ChatTurnStatus.awaitingToolConfirmation,
        awaitingAnswer => ChatTurnStatus.awaitingUserInteraction,
      };
}

/// One turn completion, or one distinct interaction within an active turn.
typedef InAppTaskNoticeKey = ({
  int groupId,
  int turnId,
  InAppTaskNoticeKind kind,
  int? checkpointMessageId,
});

/// An in-app navigation receipt containing only local record identifiers.
final class InAppTaskNotice {
  const InAppTaskNotice({
    required this.groupId,
    required this.turnId,
    required this.kind,
    required this.createdAt,
    this.messageId,
    this.isRead = false,
  });

  final int groupId;
  final int turnId;
  final InAppTaskNoticeKind kind;
  final DateTime createdAt;

  /// Exact timeline destination when the owning projection has a visible row.
  final int? messageId;

  /// Opens clear the badge while keeping the result available for browsing.
  final bool isRead;

  InAppTaskNoticeKey get key => (
        groupId: groupId,
        turnId: turnId,
        kind: kind,
        checkpointMessageId: kind.requiresInput ? messageId : null,
      );
}

/// Persistent app-wide results and interaction entry points, newest first.
final inAppTaskNoticesProvider =
    NotifierProvider<InAppTaskNotices, List<InAppTaskNotice>>(
        InAppTaskNotices.new);

/// A fresh delivery for a mounted UI. Inbox restoration is intentionally quiet.
final liveInAppTaskNoticeProvider =
    StateProvider<InAppTaskNotice?>((ref) => null);

class InAppTaskNotices extends Notifier<List<InAppTaskNotice>> {
  static const _preferenceKey = 'chat.inAppTaskNotices';
  static const _maxNotices = 50;
  static const _maxObserved = 128;

  final _writes = SerialOperations();
  final _observed = <InAppTaskNoticeKey>{};
  SharedPreferences? _preferences;
  int _generation = 0;
  int? _personalTaskRecoveryTurnId;

  @override
  List<InAppTaskNotice> build() {
    _generation++;
    ref.onDispose(() => _generation++);
    _observed.clear();
    _personalTaskRecoveryTurnId = null;
    try {
      _preferences = ref.watch(sharedPreferencesProvider);
      final encoded = _preferences?.getString(_preferenceKey);
      if (encoded == null) return const [];
      final decoded = jsonDecode(encoded);
      if (decoded
          case {
            'observed': final List observed,
            'notices': final List notices,
          }) {
        final recoveryTurnId = decoded['personalTaskRecoveryTurnId'];
        if (recoveryTurnId is int && recoveryTurnId >= 0) {
          _personalTaskRecoveryTurnId = recoveryTurnId;
        }
        _observed.addAll(observed.map(_decodeKey).nonNulls.take(_maxObserved));
        final restored = <InAppTaskNotice>[];
        for (final item in notices.take(_maxNotices)) {
          if (item
              case {
                'key': final Object key,
                'createdAt': final int createdAt,
              } when createdAt >= 0 && createdAt <= 8640000000000000) {
            final identity = _decodeKey(key);
            if (identity == null) continue;
            final messageId = item['messageId'];
            restored.add(InAppTaskNotice(
              groupId: identity.groupId,
              turnId: identity.turnId,
              kind: identity.kind,
              createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
              messageId: messageId is int && messageId > 0 ? messageId : null,
              isRead: item['isRead'] == true,
            ));
          }
        }
        return List.unmodifiable(restored);
      }
    } on UnimplementedError {
      // A scope without platform preferences can still collect live notices.
      _preferences = null;
    } catch (_) {
      Logger.w('TaskNotifications', 'Could not read in-app notices');
    }
    return const [];
  }

  /// Returns whether a committed outcome created a new visible inbox entry.
  bool record(InAppTaskNotice notice,
      {bool allowVisibleSuppression = true, bool announce = true}) {
    if (notice.groupId <= 0 ||
        notice.turnId <= 0 ||
        (notice.kind.requiresInput && (notice.messageId ?? 0) <= 0) ||
        !_observed.add(notice.key)) {
      return false;
    }
    if (_observed.length > _maxObserved) _observed.remove(_observed.first);
    final inView = allowVisibleSuppression &&
        ref.read(chatReadingPositionProvider).isFollowingLatest(notice.groupId);
    var added = false;
    if (!inView && !state.any((entry) => entry.key == notice.key)) {
      // Cold recovery can discover a result after newer notices have arrived.
      final next = [notice, ...state]..sort((left, right) {
          final time = right.createdAt.compareTo(left.createdAt);
          return time == 0 ? right.turnId.compareTo(left.turnId) : time;
        });
      final retained = next.take(_maxNotices).toList(growable: false);
      added = retained.contains(notice);
      if (added) {
        state = List.unmodifiable(retained);
        if (announce) {
          ref.read(liveInAppTaskNoticeProvider.notifier).state = notice;
        }
      }
    }
    _persist();
    return added;
  }

  /// Last durable turn included in a cold personal-task result scan.
  int? get personalTaskRecoveryTurnId => _personalTaskRecoveryTurnId;

  /// Checkpoints a scan after collecting its notices into the same snapshot.
  void advancePersonalTaskRecovery(int throughTurnId) {
    if (throughTurnId <= (_personalTaskRecoveryTurnId ?? -1)) return;
    _personalTaskRecoveryTurnId = throughTurnId;
    _persist();
  }

  /// Retires a resolved interaction, keeping a still-pending checkpoint.
  void retainCurrentInteraction(
    int groupId,
    InAppTaskNoticeKey? current, {
    required int throughTurnId,
  }) {
    _remove((entry) =>
        entry.groupId == groupId &&
        entry.turnId <= throughTurnId &&
        entry.kind.requiresInput &&
        entry.key != current);
  }

  /// Removes exactly the notice the user opened or dismissed.
  void dismiss(InAppTaskNotice notice) =>
      _remove((entry) => entry.key == notice.key);

  /// Clears only the selected notice and preserves the accumulated list.
  void markRead(InAppTaskNotice notice) =>
      _markRead((entry) => entry.key == notice.key);

  /// Acknowledges a result from its owning conversation's reader.
  void markResultRead(int groupId, int messageId) => _markRead((entry) =>
      entry.groupId == groupId &&
      entry.messageId == messageId &&
      !entry.kind.requiresInput);

  void _markRead(bool Function(InAppTaskNotice) matches) {
    final index = state.indexWhere((entry) => !entry.isRead && matches(entry));
    if (index < 0) return;
    final current = state[index];
    final next = [...state];
    next[index] = InAppTaskNotice(
      groupId: current.groupId,
      turnId: current.turnId,
      kind: current.kind,
      createdAt: current.createdAt,
      messageId: current.messageId,
      isRead: true,
    );
    state = List.unmodifiable(next);
    _persist();
  }

  /// Discards navigation entries belonging to a deleted conversation.
  void removeForGroup(int groupId) =>
      _remove((entry) => entry.groupId == groupId);

  /// Validates recovered notices after startup settles interrupted turns.
  Future<void> reconcile() async {
    final recovered = state;
    if (recovered.isEmpty) return;
    final generation = _generation;
    final store = ref.read(databaseProvider);
    final repository = ref.read(chatTurnRepositoryProvider);
    final stale = await Future.wait(recovered.map((notice) async {
      try {
        final turn = await repository.getTurn(notice.turnId);
        final expected = notice.kind.expectedStatus;
        if (turn == null ||
            turn.groupId != notice.groupId ||
            turn.status != expected) {
          return notice;
        }
        if (!notice.kind.requiresInput) return null;
        if (store is! LocalChatHistory) return notice;
        final source = (await store.interactionMessagesSince(
                notice.groupId, notice.createdAt))
            .where((message) => message.id == notice.messageId)
            .singleOrNull;
        if (source != null &&
            await repository.isPendingInteraction(
              groupId: notice.groupId,
              turnId: notice.turnId,
              expected: expected,
              source: source,
            )) {
          return null;
        }
        return notice;
      } catch (_) {
        Logger.w('TaskNotifications', 'Could not check a saved in-app notice');
        return null;
      }
    }));
    if (_generation == generation) {
      final removed = stale.nonNulls.map((notice) => notice.key).toSet();
      _remove((entry) => removed.contains(entry.key));
    }
  }

  void _remove(bool Function(InAppTaskNotice) remove) {
    final remaining = state.where((entry) => !remove(entry)).toList();
    if (remaining.length == state.length) return;
    state = List.unmodifiable(remaining);
    _persist();
  }

  static List<Object?> _encodeKey(InAppTaskNoticeKey key) =>
      [key.groupId, key.turnId, key.kind.name, key.checkpointMessageId];

  static InAppTaskNoticeKey? _decodeKey(Object? value) {
    if (value
        case [
          final int groupId,
          final int turnId,
          final String kindName,
          final int? checkpointMessageId,
        ] when groupId > 0 && turnId > 0) {
      final kind = InAppTaskNoticeKind.values
          .where((kind) => kind.name == kindName)
          .singleOrNull;
      if (kind == null ||
          (kind.requiresInput && (checkpointMessageId ?? 0) <= 0)) {
        return null;
      }
      return (
        groupId: groupId,
        turnId: turnId,
        kind: kind,
        checkpointMessageId: kind.requiresInput ? checkpointMessageId : null,
      );
    }
    return null;
  }

  void _persist() {
    final preferences = _preferences;
    if (preferences == null) return;
    final encoded = jsonEncode({
      'observed': _observed.map(_encodeKey).toList(),
      if (_personalTaskRecoveryTurnId != null)
        'personalTaskRecoveryTurnId': _personalTaskRecoveryTurnId,
      'notices': [
        for (final notice in state)
          {
            'key': _encodeKey(notice.key),
            'createdAt': notice.createdAt.millisecondsSinceEpoch,
            'messageId': notice.messageId,
            if (notice.isRead) 'isRead': true,
          },
      ],
    });
    unawaited(_writes.run(() async {
      try {
        if (await preferences.setString(_preferenceKey, encoded)) return;
      } catch (_) {
        // Keep the current in-app notices available even if storage fails.
      }
      Logger.w('TaskNotifications', 'Could not save in-app notices');
    }));
  }
}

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
