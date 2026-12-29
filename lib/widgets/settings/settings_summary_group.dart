import 'package:ai_chat/theme/app_control_style.dart';
import 'package:flutter/material.dart';

import '../../theme/app_spacing.dart';
import '../../theme/app_theme_spec.dart';

/// Shared overview group used by the settings landing page.
class SettingsSummaryGroup extends StatelessWidget {
  const SettingsSummaryGroup({
    super.key,
    required this.title,
    required this.children,
    this.headerTrailing,
  });

  final String title;
  final List<Widget> children;
  final Widget? headerTrailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(spacing.md, 0, spacing.md, spacing.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: context.uiType(13,
                      color: colors.secondaryText, weight: FontWeight.w500),
                ),
              ),
              if (headerTrailing != null) headerTrailing!,
            ],
          ),
        ),
        Material(
          color: colors.paper,
          surfaceTintColor: Colors.transparent,
          elevation: 2,
          shadowColor: colors.core.elevation.shadowColor,
          borderRadius:
              BorderRadius.circular(colors.core.radius.lg + spacing.xxs),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: spacing.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}
