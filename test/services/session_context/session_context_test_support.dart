import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

export '../../testing/testing.dart' show FakeBaseLLM;

void initSessionContextTestDatabase() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
}

SessionTokenBudgetService createTestTokenBudgetService({
  required int maxContextTokens,
  required int reservedOutputTokens,
  required int safetyMarginTokens,
}) {
  return SessionTokenBudgetService(
    modelBudgetRegistry: ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: const {},
      fallbackProfile: ModelBudgetProfile(
        modelId: 'test-fallback',
        maxContextTokens: maxContextTokens,
        reservedOutputTokens: reservedOutputTokens,
        reasoningReserveTokens: 0,
        safetyMarginTokens: safetyMarginTokens,
        compactionConfig: const ContextCompactionConfig(
          autoCompactBufferTokens: 0,
        ),
      ),
    ),
  );
}

int countOccurrences(String source, String needle) {
  if (needle.isEmpty) {
    return 0;
  }
  var start = 0;
  var count = 0;
  while (true) {
    final index = source.indexOf(needle, start);
    if (index < 0) {
      return count;
    }
    count += 1;
    start = index + needle.length;
  }
}
