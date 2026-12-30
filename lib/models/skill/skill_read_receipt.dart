import '../tool/tool_result.dart';
import 'invoked_skill_context.dart';

/// Identifies the installed Skill whose instructions were loaded in a turn.
class SkillReadReceipt {
  const SkillReadReceipt._({
    required this.skillId,
    required this.name,
    required this.qualifiedPath,
  });

  /// Receipt metadata attached to an explicitly accepted user input event.
  static const inputEventKey = 'skillReadReceipt';

  /// User message that anchors the receipt created by a slash invocation.
  static const sourceMessageIdKey = 'skillReceiptSourceMessageId';

  /// Installed Skill identity.
  final String skillId;

  /// Display name captured when the instructions were read.
  final String name;

  /// Agent path of the installation that supplied the instructions.
  final String qualifiedPath;

  /// Creates a display receipt from the host's successful slash activation.
  factory SkillReadReceipt.fromInvocation(InvokedSkillContext skill) =>
      SkillReadReceipt._(
        skillId: skill.skillId,
        name: skill.name,
        qualifiedPath: skill.qualifiedPath,
      );

  /// Parses an actual read or reload of Skill instructions.
  static SkillReadReceipt? fromResult(ToolResult result) {
    if (result.toolName != 'skill' ||
        result.status != ToolExecutionStatus.success ||
        result.data['reloadPerformed'] != true) {
      return null;
    }
    return fromJson(result.data);
  }

  /// Decodes a recorded receipt identity.
  static SkillReadReceipt? fromJson(Object? payload) {
    if (payload is! Map) return null;
    final id = payload['skillId'];
    final name = payload['name'];
    final path = payload['qualifiedPath'];
    if (id is! String ||
        id.trim().isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        path is! String ||
        path.trim().isEmpty) {
      return null;
    }
    return SkillReadReceipt._(
      skillId: id.trim(),
      name: name.trim(),
      qualifiedPath: path.trim(),
    );
  }

  /// Encodes the receipt identity without instruction text or arguments.
  Map<String, dynamic> toJson() => {
        'skillId': skillId,
        'name': name,
        'qualifiedPath': qualifiedPath,
      };
}
