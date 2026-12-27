import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat/send_message_request.dart';
import '../utils/logger.dart';
import 'chat_dependency_providers.dart';

export '../models/chat/send_message_request.dart' show SendMessageDispatchMode;

/// Default for a new submission during a running local turn. Changing this
/// preference never changes the dispatch mode of a previously submitted item.
final followUpModeProvider =
    StateNotifierProvider<FollowUpMode, SendMessageDispatchMode>((ref) {
  try {
    return FollowUpMode(ref.watch(sharedPreferencesProvider));
  } on UnimplementedError {
    // The composer can mount before bootstrap supplies local preferences.
    return FollowUpMode(null);
  }
});

/// A device-wide choice shared by the settings page and all composers.
class FollowUpMode extends StateNotifier<SendMessageDispatchMode> {
  FollowUpMode(this._preferences)
      : super(_preferences?.get(_key) == SendMessageDispatchMode.steer.name
            ? SendMessageDispatchMode.steer
            : SendMessageDispatchMode.queue);

  static const _key = 'chat.followUpMode';
  final SharedPreferences? _preferences;

  /// Apply the choice synchronously so a send after closing settings uses it.
  Future<void> setMode(SendMessageDispatchMode mode) async {
    if (state == mode) return;
    state = mode;
    final preferences = _preferences;
    if (preferences == null) return;
    try {
      if (await preferences.setString(_key, mode.name)) return;
    } catch (_) {
      // Keep the user's selection for this session even if storage is offline.
    }
    Logger.w('FollowUpMode', 'Could not persist follow-up preference');
  }
}
