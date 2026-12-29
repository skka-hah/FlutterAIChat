import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_group.dart';
import '../utils/logger.dart';
import 'chat_dependency_providers.dart';

/// Presentation only. Moving a conversation leaves its runtime and history intact.
enum ChatPlacement { recent, pinned, archived }

/// One device's sidebar choices. No titles or message bodies are persisted here.
final chatListPlacementProvider =
    StateNotifierProvider<ChatListPlacement, Map<int, ChatPlacement>>((ref) {
  try {
    return ChatListPlacement(ref.watch(sharedPreferencesProvider));
  } on UnimplementedError {
    return ChatListPlacement(null);
  }
});

/// Sort within each section using the original last-message order.
List<ChatGroup> visibleConversations(
  List<ChatGroup> groups,
  Map<int, ChatPlacement> placements, {
  required String query,
  required bool archivedOnly,
  bool includeArchived = false,
}) {
  final pinned = <ChatGroup>[];
  final rest = <ChatGroup>[];
  final needle = query.trim().toLowerCase();
  for (final group in groups) {
    final place = placements[group.id];
    final archived = place == ChatPlacement.archived;
    if (archivedOnly && !archived) continue;
    if (!archivedOnly && !includeArchived && archived && needle.isEmpty) {
      continue;
    }
    if (!group.title.toLowerCase().contains(needle)) continue;
    (place == ChatPlacement.pinned ? pinned : rest).add(group);
  }
  return [...pinned, ...rest];
}

/// Persist each placement independently so concurrent edits never replace
/// another conversation's preference. An absent preference means recent.
class ChatListPlacement extends StateNotifier<Map<int, ChatPlacement>> {
  ChatListPlacement(this._preferences) : super(_read(_preferences));

  final SharedPreferences? _preferences;
  static const _prefix = 'chat.sidebar.';

  static Map<int, ChatPlacement> _read(SharedPreferences? preferences) {
    final result = <int, ChatPlacement>{};
    if (preferences == null) return result;
    for (final key
        in preferences.getKeys().where((k) => k.startsWith(_prefix))) {
      final id = int.tryParse(key.substring(_prefix.length));
      if (id == null) continue;
      final value = preferences.get(key);
      if (value == ChatPlacement.pinned.name) result[id] = ChatPlacement.pinned;
      if (value == ChatPlacement.archived.name) {
        result[id] = ChatPlacement.archived;
      }
    }
    return result;
  }

  /// Update synchronously for the drawer. Restore the previous position if
  /// the platform rejects the write, unless a newer choice has replaced it.
  Future<bool> move(int id, ChatPlacement place) async {
    final previous = state[id] ?? ChatPlacement.recent;
    if (place == previous) return true;
    final next = {...state};
    void apply(Map<int, ChatPlacement> entries, ChatPlacement value) {
      if (value == ChatPlacement.recent) {
        entries.remove(id);
      } else {
        entries[id] = value;
      }
    }

    apply(next, place);
    state = next;
    final prefs = _preferences;
    if (prefs == null) return true;
    final key = '$_prefix$id';
    try {
      final ok = place == ChatPlacement.recent
          ? await prefs.remove(key)
          : await prefs.setString(key, place.name);
      if (ok) return true;
    } catch (_) {
      // Do not log conversation data.
    }
    Logger.w('ChatListPlacement', 'Could not persist sidebar preference');
    if (mounted && (state[id] ?? ChatPlacement.recent) == place) {
      final restored = {...state};
      apply(restored, previous);
      state = restored;
    }
    return false;
  }
}
