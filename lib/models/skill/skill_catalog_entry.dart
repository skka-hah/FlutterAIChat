/// The entry point requesting to load an installed skill.
enum SkillInvocationSource { model, user }

/// Lightweight skill list entry exposed to runtime reminders and the Skill tool.
class SkillCatalogEntry {
  /// Stable local identifier derived from the installed skill directory.
  final String id;

  /// Human-readable skill name shown to the model and settings UI.
  final String name;

  /// Short description displayed in the available skills reminder.
  final String description;

  /// Optional environment requirements declared by the skill author.
  final String? compatibility;

  /// Canonical agent path hint for resolving this installed skill.
  final String qualifiedPath;

  /// Whether the skill is currently enabled for runtime use.
  final bool isEnabled;

  /// This installation is maintained by the app.
  final bool isPreinstalled;

  /// Whether the author permits discovery and loading by the planner.
  final bool modelInvocable;

  /// Whether the author permits explicit slash invocation.
  final bool userInvocable;

  const SkillCatalogEntry({
    required this.id,
    required this.name,
    required this.description,
    this.compatibility,
    required this.qualifiedPath,
    required this.isEnabled,
    this.isPreinstalled = false,
    this.modelInvocable = true,
    this.userInvocable = true,
  });

  /// Updates display metadata after a successful enable preference change.
  SkillCatalogEntry withEnabled(bool enabled) => SkillCatalogEntry(
        id: id,
        name: name,
        description: description,
        compatibility: compatibility,
        qualifiedPath: qualifiedPath,
        isEnabled: enabled,
        isPreinstalled: isPreinstalled,
        modelInvocable: modelInvocable,
        userInvocable: userInvocable,
      );

  /// Applies the installation switch and the author's invocation policy.
  bool allowsInvocation(SkillInvocationSource source) =>
      isEnabled &&
      switch (source) {
        SkillInvocationSource.model => modelInvocable,
        SkillInvocationSource.user => userInvocable,
      };
}

/// Normalizes an installed directory name or a user-supplied skill alias.
String normalizeSkillId(String value) => value
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');
