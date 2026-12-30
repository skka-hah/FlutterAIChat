import 'dart:convert';

import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';
import '../../models/skill/skill_read_cursor.dart';

/// Formats planner-visible skill context with stable limits and metadata.
class SkillContextFormatter {
  final int maxCatalogItems;
  final int maxInstructionCharacters;
  static const _descriptionLimit = 220;
  static const _catalogCharacterLimit = 4600;

  const SkillContextFormatter({
    this.maxCatalogItems = 20,
    this.maxInstructionCharacters = SkillReadCursor.pageCharacters,
  });

  String formatCatalogReminder(List<SkillCatalogEntry> skills) {
    final enabled =
        skills.where((skill) => skill.isEnabled).toList(growable: false)
          ..sort((a, b) {
            final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
            return byName != 0 ? byName : a.id.compareTo(b.id);
          });
    if (enabled.isEmpty) {
      return '';
    }

    final limit = maxCatalogItems < 0 ? 0 : maxCatalogItems;
    final lines = <String>[
      'The following skills are available for use with the Skill tool:',
      '',
    ];
    var characters = 0;
    var shown = 0;
    for (final skill in enabled.take(limit)) {
      final line = '- ${catalogLine(skill)}';
      characters += line.length + 1;
      if (characters > _catalogCharacterLimit) break;
      lines.add(line);
      shown++;
    }
    final omitted = enabled.length - shown;
    if (omitted > 0) {
      lines.add(
          '... $omitted more ${omitted == 1 ? 'skill' : 'skills'} omitted.');
      lines.add(
          'Use the skill tool with catalog_query to find additional skills. '
          'Use an empty query to browse the full catalog.');
    }
    return lines.join('\n');
  }

  /// A bounded, single-line listing that keeps the callable identifier visible.
  String catalogLine(SkillCatalogEntry skill) {
    final name = _compact(skill.name, 80);
    final label = name == skill.id ? name : '${skill.id} ($name)';
    return '$label: ${_compact(skill.description, _descriptionLimit)}';
  }

  InvokedSkillContext prepareInvokedContext(InvokedSkillContext context) {
    final limit = maxInstructionCharacters < 0 ? 0 : maxInstructionCharacters;
    if (context.instructionBody.length <= limit) {
      return context;
    }
    final end = SkillReadCursor.endOffset(context.instructionBody, 0, limit);
    final cursor = context.readContinuation;
    final originalLength =
        context.originalInstructionLength ?? context.instructionBody.length;
    return InvokedSkillContext(
      skillId: context.skillId,
      name: context.name,
      qualifiedPath: context.qualifiedPath,
      baseDirectory: context.baseDirectory,
      instructionBody: context.instructionBody.substring(0, end),
      compatibility: context.compatibility,
      instructionBodyTruncated: true,
      originalInstructionLength: originalLength,
      readContinuation: cursor == null
          ? null
          : SkillReadCursor(
              filePath: cursor.filePath,
              characterOffset: cursor.characterOffset +
                  (context.instructionBodyTruncated
                      ? end - context.instructionBody.length
                      : end),
              contentHash: cursor.contentHash,
            ),
    );
  }

  String formatInvokedReminder(InvokedSkillContext context) {
    final lines = <String>[
      '<system-reminder>',
      'The following skills were invoked in this session. Continue to follow these guidelines:',
      '',
      '### Skill: ${context.name}',
      'Path: ${context.qualifiedPath}',
      '',
      'Base directory for this skill: ${context.baseDirectory}',
      if (context.compatibility case final compatibility?)
        'Environment requirements declared by the author: ${_compact(compatibility, 500)}',
      'Use tools available for this turn. If a required capability is missing, '
          'follow a supported alternative in the skill or report the missing dependency.',
      '',
      context.instructionBody,
      if (context.instructionBodyTruncated) ...[
        '',
        '[truncated] Skill instructions were shortened from ${context.originalInstructionLength ?? 'unknown'} characters for planner context.',
        if (context.readContinuation case final cursor?)
          'Continue reading the Skill instructions with Read using these arguments: '
              '${jsonEncode(cursor.toJson())}. Follow each next Read until the body is complete.',
        if (context.readContinuation == null)
          'Read ${context.baseDirectory}/SKILL.md for the remaining instructions.',
      ],
      '</system-reminder>',
    ];
    return lines.join('\n');
  }

  String _compact(String text, int limit) {
    final line = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (line.length <= limit) return line;
    return '${line.substring(0, limit - 1)}…';
  }
}
