import '../../models/chat_event.dart';
import '../../models/skill/bundled_skill.dart';
import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';

/// Detects whether a skill has already been successfully invoked in a turn.
class SkillInvocationGuard {
  const SkillInvocationGuard();

  /// Host state carrying active instructions to a compacted continuation.
  static const continuationKey = 'compacted_active_skills';
  static const _sourceKey = 'invocationSource';

  /// Checks host-recorded activation. Metadata and third-party aliases cannot
  /// make an action scoped to a first-party Skill available.
  bool hasPreinstalledActivation(List<ChatEvent> events, String skillId) =>
      events.any((event) {
        final activation =
            _reminderActivationFor(event) ?? _toolActivationFor(event);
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
      if (_reminderActivationFor(event)?['skillId'] == skillId) {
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

  /// Collects complete activation records from the current task's ledger.
  Map<String, Map<String, dynamic>> activeSkills(Iterable<ChatEvent> events) {
    final active = <String, Map<String, dynamic>>{};
    for (final event in events) {
      final data = _reminderActivationFor(event) ?? _toolActivationFor(event);
      final skill = InvokedSkillContext.tryFromJson(data);
      if (skill == null || skill.skillId.isEmpty) continue;
      active.putIfAbsent(
        skill.skillId,
        () => {
          ...skill.toJson(),
          _sourceKey: explicitActivationFor(event) == null
              ? SkillInvocationSource.model.name
              : SkillInvocationSource.user.name,
        },
      );
    }
    return active;
  }

  /// Source of a host materialized activation reminder after compaction.
  static SkillInvocationSource activationSource(Map<String, dynamic> record) =>
      record[_sourceKey] == SkillInvocationSource.model.name
          ? SkillInvocationSource.model
          : SkillInvocationSource.user;

  /// Records the fact of activation in a task summary without copying its
  /// instructions into the summarizer or compacted conversation history.
  static String? summaryLabel(ChatEvent event) {
    final data = _reminderActivationFor(event) ?? _toolActivationFor(event);
    final name = data?['name'];
    if (name is String && name.isNotEmpty) return 'Used Skill: $name.';
    if (event.payloadJson?['data']
        case {'filePath': final String path, 'characterOffset': int _}
        when event.eventType == ChatEventType.toolResult &&
            event.payloadJson?['toolName'] == 'Read' &&
            event.payloadJson?['status'] == 'success') {
      return 'Read Skill instructions from $path.';
    }
    return null;
  }

  /// Identifies the retained instruction preamble rather than new task work.
  static bool isActivationReminder(ChatEvent event) =>
      _reminderActivationFor(event) != null;

  /// Stores an activation separately from the text sent to the model.
  static Map<String, dynamic> reminderPayload(
    InvokedSkillContext context,
    SkillInvocationSource source,
  ) =>
      {...context.toJson(), _sourceKey: source.name};

  /// Returns activation metadata only from a persisted slash reminder event.
  static Map<String, dynamic>? explicitActivationFor(ChatEvent event) {
    final activation = _reminderActivationFor(event);
    return activation != null &&
            activationSource(activation) == SkillInvocationSource.user
        ? activation
        : null;
  }

  static Map<String, dynamic>? _reminderActivationFor(ChatEvent event) {
    if (event.eventType != ChatEventType.userMessage ||
        event.userMessageKind != ChatEventUserMessageKind.systemReminder) {
      return null;
    }
    final data = event.payloadJson?[InvokedSkillContext.explicitEventKey];
    return data is Map<String, dynamic> ? data : null;
  }
}
