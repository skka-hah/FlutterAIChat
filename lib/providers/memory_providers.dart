import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/context/planner_context_carrier.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../services/chat_service.dart';
import '../services/memory/memory_session.dart';
import '../services/memory/memory_store.dart';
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

/// Bind the exact side slot of this turn. Do not infer a provider when absent.
MemorySession? createMemorySession(Ref ref, LLMConfig? side) {
  final style = side?.apiStyle;
  if (side == null || style == null) return null;
  final store = ref.read(memoryStoreProvider);
  if (store == null) return null;
  final settings = ref.read(appSettingsRepositoryProvider);
  final use = settings.useSavedMemory;
  final save = settings.saveMemoryAutomatically;
  if (!use && !save) return null;
  final llm = ref.read(chatServiceProvider).llm;
  return MemorySession(
    store: store,
    canRecall: () async =>
        use &&
        settings.useSavedMemory &&
        !(await settings.getBlockedToolNames()).contains('Read'),
    canSave: () async =>
        save &&
        settings.saveMemoryAutomatically &&
        !(await settings.getBlockedToolNames())
            .any((name) => const {'Read', 'Write'}.contains(name)),
    decide: (instruction, data) async {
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
