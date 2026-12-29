import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';

/// Shared grouped section for settings management and editing pages.
class SettingsGroupSection extends StatelessWidget {
  final String title;
  final Widget child;
  final String? summary;

  /// Avoid a second panel around a list of independently grouped items.
  final bool framed;

  const SettingsGroupSection({
    super.key,
    required this.title,
    required this.child,
    this.summary,
    this.framed = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(left: spacing.xs, bottom: spacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: colors.primaryText,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              if ((summary ?? '').trim().isNotEmpty) ...[
                SizedBox(height: spacing.xxs),
                Text(
                  summary!.trim(),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.secondaryText,
                        height: 1.4,
                      ),
                ),
              ],
            ],
          ),
        ),
        if (!framed)
          child
        else
          AppSurface(
            padding: EdgeInsets.all(spacing.lg),
            child: SizedBox(width: double.infinity, child: child),
          ),
      ],
    );
  }
}
