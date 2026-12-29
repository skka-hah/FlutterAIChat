import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/model_recommendation_controller.dart';
import 'chat_dependency_providers.dart';
import 'chat_send_state_providers.dart';

/// Recommendation state survives settings views and shares the chat run quota.
/// The settings repository also supplies private, editable recovery inputs.
final modelRecommendationControllerProvider =
    ChangeNotifierProvider<ModelRecommendationController>((ref) {
  return ModelRecommendationController(
    repository: ref.watch(appSettingsRepositoryProvider),
    runManager: ref.watch(agentRunManagerProvider),
  );
});
