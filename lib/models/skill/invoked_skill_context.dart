import 'skill_descriptor.dart';
import 'skill_read_cursor.dart';

/// Structured payload describing one skill that was explicitly invoked.
class InvokedSkillContext {
  /// Structured metadata on the reminder event for a user-invoked skill.
  static const explicitEventKey = 'skillActivation';

  /// Stable local identifier of the installed skill.
  final String skillId;

  /// Human-readable skill name shown in reminders and debugging surfaces.
  final String name;

  /// Canonical agent path used to identify the invoked skill in context.
  final String qualifiedPath;

  /// Agent path of the directory that contains the installed skill files.
  final String baseDirectory;

  /// Full instruction body loaded from the local `SKILL.md` file.
  final String instructionBody;

  /// Author-declared environment requirements when supplied.
  final String? compatibility;

  /// Whether the planner-visible skill instruction body was shortened.
  final bool instructionBodyTruncated;

  /// Original instruction body length before planner-visible truncation.
  final int? originalInstructionLength;

  /// Exact next Read call when this activation exposed only part of the body.
  final SkillReadCursor? readContinuation;

  const InvokedSkillContext({
    required this.skillId,
    required this.name,
    required this.qualifiedPath,
    required this.baseDirectory,
    required this.instructionBody,
    this.compatibility,
    this.instructionBodyTruncated = false,
    this.originalInstructionLength,
    this.readContinuation,
  });

  /// Creates the same invocation payload for model and user entry points.
  factory InvokedSkillContext.fromDescriptor(SkillDescriptor descriptor) =>
      InvokedSkillContext(
        skillId: descriptor.id,
        name: descriptor.name,
        qualifiedPath: descriptor.skillRootPath,
        baseDirectory: descriptor.skillRootPath,
        instructionBody: descriptor.bodyText,
        compatibility: descriptor.compatibility,
        readContinuation: switch (descriptor.contentHash) {
          final String hash => SkillReadCursor(
              filePath: descriptor.entryFilePath,
              characterOffset: descriptor.bodyOffset,
              contentHash: hash,
            ),
          null => null,
        },
      );

  /// Decodes an invocation stored in a turn seed or a successful tool result.
  static InvokedSkillContext? tryFromJson(Object? payload) {
    if (payload is! Map) return null;
    final id = payload['skillId'];
    final name = payload['name'];
    final path = payload['qualifiedPath'];
    final baseDirectory = payload['baseDirectory'];
    final body = payload['instructionBody'];
    if (name is! String ||
        name.trim().isEmpty ||
        path is! String ||
        path.trim().isEmpty ||
        baseDirectory is! String ||
        baseDirectory.trim().isEmpty ||
        body is! String) {
      return null;
    }
    final compatibility = payload['compatibility'];
    return InvokedSkillContext(
      skillId: id is String ? id : '',
      name: name,
      qualifiedPath: path,
      baseDirectory: baseDirectory,
      instructionBody: body,
      compatibility: compatibility is String ? compatibility : null,
      instructionBodyTruncated: payload['instructionBodyTruncated'] == true,
      originalInstructionLength: int.tryParse(
        payload['originalInstructionLength']?.toString() ?? '',
      ),
      readContinuation:
          SkillReadCursor.tryFromJson(payload[SkillReadCursor.payloadKey]),
    );
  }

  /// Omits instructions when the event content already contains the reminder.
  Map<String, dynamic> toJson({bool includeInstructions = true}) {
    return {
      'skillId': skillId,
      'name': name,
      'qualifiedPath': qualifiedPath,
      'baseDirectory': baseDirectory,
      if (includeInstructions) 'instructionBody': instructionBody,
      if (compatibility != null) 'compatibility': compatibility,
      if (instructionBodyTruncated)
        'instructionBodyTruncated': instructionBodyTruncated,
      if (originalInstructionLength != null)
        'originalInstructionLength': originalInstructionLength,
      if (instructionBodyTruncated && readContinuation != null)
        SkillReadCursor.payloadKey: readContinuation!.toJson(),
    };
  }
}
