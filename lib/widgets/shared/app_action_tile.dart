import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';

/// A named action on a spacious sheet. In a toolbar prefer a single icon.
class AppActionTile extends StatelessWidget {
  const AppActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.emphasized = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool emphasized;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final ink = destructive
        ? Theme.of(context).colorScheme.error
        : emphasized
            ? spec.workflowRunning
            : spec.primaryText;
    final fill = emphasized || destructive
        ? Color.alphaBlend(ink.withValues(alpha: .09), spec.paper)
        : spec.userBubbleSurface;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    return Semantics(
      button: true,
      child: AppPressFeedback(
        shape: RoundedRectangleBorder(borderRadius: radius),
        tintColor: ink,
        child: Material(
          color: fill,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            highlightColor: Colors.transparent,
            onTap: onPressed,
            child: Container(
              constraints: const BoxConstraints(minHeight: 80),
              padding:
                  EdgeInsets.symmetric(vertical: gap.sm, horizontal: gap.xxs),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(icon, size: AppIconSize.lg, color: ink),
                  SizedBox(height: gap.xs),
                  Text(label,
                      textAlign: TextAlign.center,
                      style: context.uiText(AppTextRole.caption,
                          color: ink, weight: FontWeight.w500)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reflow actions at large text sizes without squeezing their labels.
class AppActionGroup extends StatelessWidget {
  const AppActionGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final gap = context.appThemeSpec.core.spacing.xs;
    final minimum = MediaQuery.textScalerOf(context).scale(64);
    return LayoutBuilder(builder: (context, constraints) {
      final count = ((constraints.maxWidth + gap) / (minimum + gap)).floor();
      final columns = count >= children.length
          ? children.length
          : count >= 2
              ? 2
              : 1;
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(spacing: gap, runSpacing: gap, children: [
        for (final child in children) SizedBox(width: width, child: child)
      ]);
    });
  }
}
