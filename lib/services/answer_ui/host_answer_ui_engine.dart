import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/chat_dependency_providers.dart';
import '../../utils/logger.dart';

/// Shared default engine instance used when no Riverpod override is provided.
final AnswerUiEngine defaultHostAnswerUiEngine = DefaultAnswerUiEngine();

/// Swappable engine provider. Replacing the entire generative UI stack only
/// requires overriding this single provider with another [AnswerUiEngine].
final answerUiEngineProvider = Provider<AnswerUiEngine>(
  (ref) => defaultHostAnswerUiEngine,
);

/// Device-wide presentation density preference (`autoRich` vs `simpleText`).
final answerUiDensityProvider =
    StateNotifierProvider<AnswerUiDensityController, AnswerUiDensity>((ref) {
  try {
    return AnswerUiDensityController(ref.watch(sharedPreferencesProvider));
  } on UnimplementedError {
    return AnswerUiDensityController(null);
  }
});

class AnswerUiDensityController extends StateNotifier<AnswerUiDensity> {
  AnswerUiDensityController(this._preferences)
      : super(_preferences?.get(_key) == AnswerUiDensity.simpleText.name
            ? AnswerUiDensity.simpleText
            : AnswerUiDensity.autoRich);

  static const _key = 'chat.answerUiDensity';
  final SharedPreferences? _preferences;

  Future<void> setDensity(AnswerUiDensity density) async {
    if (state == density) return;
    state = density;
    final preferences = _preferences;
    if (preferences == null) return;
    try {
      if (await preferences.setString(_key, density.name)) return;
    } catch (_) {
      // Preserve in-memory preference if local storage is unavailable.
    }
    Logger.w('AnswerUiDensity', 'Could not persist answer UI density');
  }
}
