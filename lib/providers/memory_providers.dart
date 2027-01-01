import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/context/planner_context_carrier.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../services/chat_service.dart';
import '../services/memory/memory_session.dart';
import '../services/memory/memory_store.dart';
import '../utils/logger.dart';
import '../utils/serial_operations.dart';
import 'chat_dependency_providers.dart';

/// Only platforms with app-private file tools support persistent topics.
final memoryStoreProvider = Provider<MemoryStore?>((ref) {
  final host = ref.watch(appBootstrapRuntimeProvider)?.fileToolHostAdapters;
  return host?.writeService == null ? null : MemoryStore(host!);
});

/// The user can recall saved notes without enabling automatic writes.
final memoryAccessProvider = Provider((ref) {
  final repository = ref.watch(appSettingsRepositoryProvider);
  return (
    recall: repository.useSavedMemory,
    save: repository.saveMemoryAutomatically
  );
});

/// Offer the local conversation control only when automatic memory is enabled.
final canPauseMemoryProvider = Provider<bool>((ref) {
  if (ref.watch(memoryStoreProvider) == null) return false;
  final access = ref.watch(memoryAccessProvider);
  return access.recall || access.save;
});

/// A paused conversation cannot use either automatic memory feature. Manual
/// file operations and the conversation's own history retain their policies.
final memoryPausedProvider =
    StateNotifierProvider.family<MemoryPause, bool, int>((ref, groupId) {
  SharedPreferences? preferences;
  try {
    preferences = ref.watch(sharedPreferencesProvider);
  } on UnimplementedError {
    // Deletion can run without a platform preferences store.
  }
  return MemoryPause._(preferences, 'memory.paused.$groupId');
});

/// Retain the choice across runs, but never reactivate work already paused.
class MemoryPause extends StateNotifier<bool> {
  MemoryPause._(this._preferences, this._key)
      : super(_preferences?.get(_key) == true);

  final SharedPreferences? _preferences;
  final String _key;
  final _writes = SerialOperations();
  int _generation = 0;

  bool Function()? _bindExecution() {
    if (state) return null;
    final generation = _generation;
    return () => mounted && generation == _generation && !state;
  }

  /// Block in-flight work immediately. Resume only after persistence succeeds.
  Future<bool> setPaused(bool paused) {
    final generation = ++_generation;
    final preferences = _preferences;
    if (preferences == null) return Future.value(false);
    if (paused) state = true;
    return _writes.run(() async {
      try {
        final ok = paused
            ? await preferences.setBool(_key, true)
            : await preferences.remove(_key);
        if (ok && mounted && generation == _generation) state = paused;
        return ok;
      } catch (_) {
        Logger.w('MemoryPause', 'Could not persist conversation preference');
        return false;
      }
    });
  }

  /// Deleting a conversation also invalidates any late automatic write.
  Future<void> clear() async {
    await setPaused(false);
  }
}

/// Bind the side slot and the owning group, independent of the active screen.
///
/// When [readOnly] is `true`, the returned session may recall saved memory
/// notes when recall is enabled, but `canSave` always returns `false` and no
/// session is created when recall is disabled. When [inheritedPauseGroupId] is
/// provided (for example, the assistant home group of a delegated worker),
/// pausing either [groupId] or [inheritedPauseGroupId] disables the session.
MemorySession? createMemorySession(
  Ref ref,
  LLMConfig? side, {
  required int groupId,
  bool readOnly = false,
  int? inheritedPauseGroupId,
}) {
  final style = side?.apiStyle;
  if (side == null || style == null) return null;
  final store = ref.read(memoryStoreProvider);
  if (store == null) return null;
  final settings = ref.read(appSettingsRepositoryProvider);
  final use = settings.useSavedMemory;
  final save = !readOnly && settings.saveMemoryAutomatically;
  final revocations = settings.memoryRevocations;
  if (readOnly && !use) return null;
  if (!use && !save) return null;
  final pauseGroupIds = <int>{
    groupId,
    if (inheritedPauseGroupId != null) inheritedPauseGroupId,
  };
  final activeChecks = <bool Function()>[];
  for (final id in pauseGroupIds) {
    final bound = ref.read(memoryPausedProvider(id).notifier)._bindExecution();
    if (bound == null) return null;
    activeChecks.add(bound);
  }
  bool active() => activeChecks.every((check) => check());
  final llm = ref.read(chatServiceProvider).llm;
  return MemorySession(
    store: store,
    canRecall: () async =>
        use &&
        settings.useSavedMemory &&
        !(await settings.getBlockedToolNames()).contains('Read') &&
        revocations.recall == settings.memoryRevocations.recall &&
        active(),
    canSave: readOnly
        ? () async => false
        : () async =>
            save &&
            settings.saveMemoryAutomatically &&
            !(await settings.getBlockedToolNames())
                .any((name) => const {'Read', 'Write'}.contains(name)) &&
            revocations.save == settings.memoryRevocations.save &&
            active(),
    decide: (instruction, data) async {
      if (!active()) return '{}';
      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.system(instruction),
          SyntheticCarrier.user(data)
        ],
        activeApiStyle: style.toChatTurnProviderStyle(),
        currentTurnRunning: false,
        config:
            ChatConfig(systemPrompt: instruction, runtimeConfigOverride: side),
        availableTools: const [],
      );
      if (decision == null ||
          !decision.isTerminal ||
          decision.toolCalls.isNotEmpty) {
        return '{}';
      }
      return decision.assistantMessage ?? '{}';
    },
  );
}
