import '../../models/chat_event.dart';
import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';

/// Detects whether a skill has already been successfully invoked in a turn.
class SkillInvocationGuard {
  const SkillInvocationGuard();

  bool wasSkillInvoked({
    required List<ChatEvent> events,
    required String skillId,
    required String skillName,
  }) {
    final normalizedId = normalizeSkillId(skillId);
    final normalizedName = normalizeSkillId(skillName);
    for (final event in events) {
      if (explicitActivationFor(event)?['skillId'] == skillId) {
        return true;
      }
      if (event.eventType != ChatEventType.toolResult) {
        continue;
      }
      final payload = event.payloadJson;
      if (payload == null ||
          payload['toolName']?.toString().trim() != 'skill') {
        continue;
      }
      if (payload['status']?.toString().trim() != 'success') {
        continue;
      }
      final rawData = payload['data'];
      if (rawData is! Map) {
        continue;
      }
      final data = Map<String, dynamic>.from(rawData);
      final existingId = normalizeSkillId(
        data['skillId']?.toString().trim() ?? '',
      );
      if (existingId.isNotEmpty) {
        if (existingId == normalizedId) return true;
        continue;
      }
      final existingName = normalizeSkillId(
        data['name']?.toString().trim() ?? '',
      );
      if (existingName.isNotEmpty &&
          (existingName == normalizedName || existingName == normalizedId)) {
        return true;
      }
    }
    return false;
  }

  /// Returns activation metadata only from a persisted slash reminder event.
  static Map<String, dynamic>? explicitActivationFor(ChatEvent event) {
    if (event.eventType != ChatEventType.userMessage ||
        event.userMessageKind != ChatEventUserMessageKind.systemReminder) {
      return null;
    }
    final data = event.payloadJson?[InvokedSkillContext.explicitEventKey];
    return data is Map<String, dynamic> ? data : null;
  }
}
