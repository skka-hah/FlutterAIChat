import '../../models/skill/invoked_skill_context.dart';
import '../../models/skill/skill_catalog_entry.dart';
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

  Future<ExplicitSkillInvocationParseResult> parse(String input) async {
    final trimmed = input.trim();
    if (!trimmed.startsWith('/')) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    final match = _command.firstMatch(trimmed);
    final lookup = match?.group(1);
    if (match == null || lookup == null) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    final descriptor = await _skillRuntimeService.loadSkillById(
      lookup,
      source: SkillInvocationSource.user,
    );
    if (descriptor == null ||
        !descriptor.allowsInvocation(SkillInvocationSource.user)) {
      return ExplicitSkillInvocationParseResult(cleanedUserText: input);
    }

    return ExplicitSkillInvocationParseResult(
      cleanedUserText: trimmed.substring(match.end).trimRight(),
      invokedSkill: const SkillContextFormatter().prepareInvokedContext(
        InvokedSkillContext.fromDescriptor(descriptor),
      ),
    );
  }
}
