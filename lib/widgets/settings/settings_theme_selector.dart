import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../theme/app_theme_spec.dart';
import '../shared/app_press_feedback.dart';

/// Each option renders the same conversation in its own semantic colors.
class SettingsThemeSelector extends StatelessWidget {
  const SettingsThemeSelector({
    super.key,
    required this.themes,
    required this.activeTheme,
    required this.onThemeSelected,
  });

  /// Ordered theme catalog, independent of screen size.
  final List<AppThemeSpec> themes;

  /// The currently applied theme, including restored preferences.
  final AppThemeSpec activeTheme;

  /// Persist the choice without dismissing settings.
  final ValueChanged<String> onThemeSelected;

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gap.xxs),
          child: Row(children: [
            Expanded(child: Text('主题', style: context.sectionTitle)),
            Flexible(
                child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text(activeTheme.displayName, style: context.captionStyle),
            )),
          ]),
        ),
        SizedBox(height: gap.sm),
        LayoutBuilder(builder: (context, box) {
          if (themes.isEmpty) return const SizedBox.shrink();
          final minWidth = MediaQuery.textScalerOf(context).scale(120);
          final columns = ((box.maxWidth + gap.sm) / (minWidth + gap.sm))
              .floor()
              .clamp(1, themes.length);
          final width = (box.maxWidth - gap.sm * (columns - 1)) / columns;
          return Wrap(
            spacing: gap.sm,
            runSpacing: gap.sm,
            children: [
              for (final theme in themes)
                SizedBox(
                  width: width,
                  child: _ThemeOption(
                    theme: theme,
                    selected: theme.id == activeTheme.id,
                    onTap: () => onThemeSelected(theme.id),
                  ),
                ),
            ],
          );
        }),
      ]),
    );
  }
}

class _ThemeOption extends StatelessWidget {
  const _ThemeOption({
    required this.theme,
    required this.selected,
    required this.onTap,
  });

  final AppThemeSpec theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gap = theme.core.spacing;
    final radius = BorderRadius.circular(theme.core.radius.lg);
    final motion = theme.core.motion;
    return Semantics(
      selected: selected,
      button: true,
      child: AppPressFeedback(
        enabled: !MediaQuery.disableAnimationsOf(context),
        child: AnimatedContainer(
          duration: context.motionDuration(motion.quick),
          curve: motion.easeOut,
          decoration: BoxDecoration(
            color: theme.chatBackground,
            borderRadius: radius,
            border: Border.all(
              color: selected ? theme.workflowRunning : theme.divider,
              width: theme.core.stroke.medium,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: AppPressFeedback(
                pressedScale: 1,
                shape: RoundedRectangleBorder(borderRadius: radius),
                child: InkWell(
                  highlightColor: Colors.transparent,
                  key: ValueKey('theme-option-${theme.id}'),
                  onTap: onTap,
                  borderRadius: radius,
                  child: Padding(
                    padding: EdgeInsets.all(gap.md),
                    child: Column(
                      children: [
                        ExcludeSemantics(child: _MiniConversation(theme)),
                        SizedBox(height: gap.sm),
                        Row(children: [
                          Expanded(
                            child: Text(theme.displayName,
                                style: context.uiType(14,
                                    color: theme.primaryText,
                                    weight: FontWeight.w500)),
                          ),
                          if (selected)
                            Icon(LucideIcons.circleCheck,
                                color: theme.workflowRunning, size: 17),
                        ]),
                      ],
                    ),
                  ),
                )),
          ),
        ),
      ),
    );
  }
}

class _MiniConversation extends StatelessWidget {
  const _MiniConversation(this.theme);
  final AppThemeSpec theme;

  @override
  Widget build(BuildContext context) {
    Widget line(double fraction, Color color, {double height = 4}) {
      return FractionallySizedBox(
        widthFactor: fraction,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(theme.core.radius.pill),
          ),
        ),
      );
    }

    final gap = theme.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: line(.54, theme.userBubbleSurface, height: 13),
        ),
        SizedBox(height: gap.xs),
        line(.45, theme.workflowRunning),
        SizedBox(height: gap.xxs),
        line(.85, theme.primaryText.withValues(alpha: .5)),
        SizedBox(height: gap.xxs),
        line(.62, theme.secondaryText.withValues(alpha: .3)),
      ],
    );
  }
}
