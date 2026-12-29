import 'package:flutter/material.dart';

import '../../models/skill/bundled_skill.dart';
import '../../theme/app_theme_context.dart';

/// Shared visual identifier for a catalog entry and its detail page.
class SkillCatalogEmblem extends StatelessWidget {
  const SkillCatalogEmblem({
    super.key,
    required this.skill,
    required this.size,
    this.prominent = false,
  });

  final BundledSkill skill;
  final double size;

  /// Uses the accent as the icon background in the detail header.
  final bool prominent;

  static Color accent(BuildContext context, BundledSkill skill) {
    final theme = context.appThemeSpec;
    return switch (skill.id) {
      'document-outline' => theme.workflowRunning,
      'source-checklist' => theme.workflowSuccess,
      _ => theme.primaryText,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.appThemeSpec;
    final color = accent(context, skill);
    final icon = switch (skill.id) {
      'document-outline' => Icons.subject_rounded,
      'source-checklist' => Icons.fact_check_outlined,
      'writing-review' => Icons.edit_note_rounded,
      'skill-creator' => Icons.add_box_outlined,
      personalTaskSkillId => Icons.event_available_outlined,
      _ => Icons.extension_outlined,
    };
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: prominent
              ? color
              : Color.alphaBlend(color.withValues(alpha: .09), theme.paper),
          borderRadius: BorderRadius.circular(theme.core.radius.lg),
        ),
        child: Icon(icon,
            size: prominent ? 24 : 21, color: prominent ? theme.paper : color),
      ),
    );
  }
}
