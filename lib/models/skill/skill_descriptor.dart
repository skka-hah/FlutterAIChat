import 'skill_catalog_entry.dart';

enum SkillSourceType {
  localInstalled,
  githubInstalled,
  bundledInstalled,
}

/// An installed skill with its instructions loaded for invocation.
class SkillDescriptor extends SkillCatalogEntry {
  /// Markdown body content used to guide the planner when the skill is active.
  final String bodyText;

  /// Agent path directory containing this installed skill.
  String get skillRootPath => qualifiedPath;

  /// Agent path to the skill entry markdown file.
  final String entryFilePath;

  /// Installation source classification used for UI and future sync logic.
  final SkillSourceType sourceType;

  const SkillDescriptor({
    required super.id,
    required super.name,
    required super.description,
    super.compatibility,
    required this.bodyText,
    required String skillRootPath,
    required this.entryFilePath,
    required this.sourceType,
    required super.isEnabled,
    super.isPreinstalled,
    super.modelInvocable,
    super.userInvocable,
  }) : super(qualifiedPath: skillRootPath);
}
