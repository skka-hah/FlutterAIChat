import '../models/chat_event.dart';
import 'chat_storage.dart';

/// Optional storage capability for loading selected turns before decoding
/// event payloads. Other stores can still serve the complete group.
abstract interface class TurnEventReader implements ChatStorage {
  /// Same order as [getEventsByGroup], restricted to the group and turn IDs.
  Future<List<ChatEvent>> getEventsForTurns(int groupId, Set<int> turnIds);

  /// Mirror SQLite's group order on Web and when combining SQLite batches.
  static int compare(ChatEvent a, ChatEvent b) {
    final time = a.createdAt.compareTo(b.createdAt);
    if (time != 0) return time;
    final sequence = a.sequence.compareTo(b.sequence);
    return sequence != 0 ? sequence : a.id!.compareTo(b.id!);
  }
}
