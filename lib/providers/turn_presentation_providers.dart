import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat/turn_presentation.dart';
import '../repositories/app_settings_repository.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// User-wide appearance preference, shared by settings and the timeline.
final turnPresentationModeProvider =
    StateNotifierProvider<TurnPresentationController, TurnPresentationMode>(
        (ref) {
  try {
    return TurnPresentationController(ref.watch(appSettingsRepositoryProvider));
  } on UnimplementedError {
    return TurnPresentationController(null);
  }
});

class TurnPresentationController extends StateNotifier<TurnPresentationMode> {
  TurnPresentationController(this._repository)
      : super(_repository?.turnPresentationMode ?? TurnPresentationMode.smart);

  final AppSettingsRepository? _repository;

  /// Apply the choice to open messages immediately, then save for next launch.
  Future<void> select(TurnPresentationMode next) async {
    if (state == next) return;
    state = next;
    await _repository?.saveTurnPresentationMode(next);
  }
}

/// The list holds these overrides across sliver recycling. Leaving the chat or
/// explicitly changing reading modes restores automatic disclosure.
final processDisclosureProvider =
    StateProvider<Map<String, ProcessDisclosure>>((ref) {
  ref.watch(currentGroupProvider.select((group) => group?.id));
  ref.watch(turnPresentationModeProvider);
  return const {};
});
