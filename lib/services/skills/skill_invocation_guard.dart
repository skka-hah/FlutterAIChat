import '../../models/chat_event.dart';
import '../../models/skill/bundled_skill.dart';
import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';

/// Detects whether a skill has already been successfully invoked in a turn.
class SkillInvocationGuard {
  const SkillInvocationGuard();

  /// Checks host-recorded activation. Metadata and third-party aliases cannot
  /// make an action scoped to a first-party Skill available.
  bool hasPreinstalledActivation(List<ChatEvent> events, String skillId) =>
      events.any((event) {
        final activation =
            explicitActivationFor(event) ?? _toolActivationFor(event);
        return activation?['skillId'] == skillId &&
            activation?['qualifiedPath'] == preinstalledSkillPath(skillId);
      });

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
      final data = _toolActivationFor(event);
      if (data == null) continue;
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

  static Map? _toolActivationFor(ChatEvent event) {
    final payload = event.payloadJson;
    final data = payload?['data'];
    if (event.eventType == ChatEventType.toolResult &&
        payload?['toolName']?.toString().trim() == 'skill' &&
        payload?['status']?.toString().trim() == 'success' &&
        data is Map) {
      return data;
    }
    return null;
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
