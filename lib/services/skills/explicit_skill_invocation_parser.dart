import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';
import '../../models/skill/skill_descriptor.dart';
import 'skill_context_formatter.dart';
import 'skill_runtime_service.dart';

class ExplicitSkillInvocationParseResult {
  /// The request after consuming a valid, leading slash token.
  final String cleanedUserText;

  /// The skill loaded for this request, if one was explicitly selected.
  final InvokedSkillContext? invokedSkill;

  const ExplicitSkillInvocationParseResult({
    required this.cleanedUserText,
    this.invokedSkill,
  });
}

/// Parses explicit user-entered skill tokens like `/verify` from the input box.
class ExplicitSkillInvocationParser {
  static final _command = RegExp(r'^/([^\s/\\]+)(?:\s+|$)');
  const ExplicitSkillInvocationParser({
    required SkillRuntimeService skillRuntimeService,
  }) : _skillRuntimeService = skillRuntimeService;

  final SkillRuntimeService _skillRuntimeService;

  /// Parses an explicit command and reuses an activation from the current task
  /// only after rechecking that the user can still invoke its installation.
  Future<ExplicitSkillInvocationParseResult> parse(
    String input, {
    Iterable<InvokedSkillContext> activeSkills = const [],
  }) async {
    final trimmed = input.trim();
    if (!trimmed.startsWith('/')) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    final match = _command.firstMatch(trimmed);
    final lookup = match?.group(1);
    if (match == null || lookup == null) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    final String cleaned = trimmed.substring(match.end).trimRight();
    const source = SkillInvocationSource.user;
    final SkillDescriptor? descriptor;
    if (activeSkills.isEmpty) {
      descriptor =
          await _skillRuntimeService.loadSkillById(lookup, source: source);
    } else {
      final entry = await _skillRuntimeService.resolveSkillForInvocation(lookup,
          source: source);
      if (entry == null) {
        return ExplicitSkillInvocationParseResult(cleanedUserText: input);
      }
      final active = activeSkills.where((skill) =>
          skill.skillId == entry.id &&
          skill.qualifiedPath == entry.qualifiedPath);
      if (active.isNotEmpty) {
        return ExplicitSkillInvocationParseResult(
          cleanedUserText: cleaned,
          invokedSkill: active.first,
        );
      }
      descriptor = await _skillRuntimeService.loadSkillForInvocation(entry,
          source: source);
    }
    if (descriptor == null || !descriptor.allowsInvocation(source)) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    return ExplicitSkillInvocationParseResult(
      cleanedUserText: cleaned,
      invokedSkill: const SkillContextFormatter().prepareInvokedContext(
        InvokedSkillContext.fromDescriptor(descriptor),
      ),
    );
  }
}
