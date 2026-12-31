import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';

/// A flat group, a distinct interactive figure, or an elevated menu.
enum AppSurfaceRole { group, figure, menu }

/// Shared paper surface. Consumers control inset and content, not shadow recipes.
class AppSurface extends StatelessWidget {
  const AppSurface(
      {super.key,
      required this.child,
      this.role = AppSurfaceRole.group,
      this.padding = EdgeInsets.zero});
  final Widget child;
  final AppSurfaceRole role;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    if (role == AppSurfaceRole.menu) {
      final shadow = spec.core.elevation.shadowColor;
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
                color: shadow, offset: const Offset(0, 6), blurRadius: 24),
            BoxShadow(
                color: shadow.withValues(alpha: shadow.a * .5),
                offset: const Offset(0, 1),
                blurRadius: 4),
          ],
        ),
        child: Material(
          color: spec.paper,
          shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(color: spec.divider, width: 0)),
          clipBehavior: Clip.antiAlias,
          child: Padding(padding: padding, child: child),
        ),
      );
    }
    final background =
        role == AppSurfaceRole.figure ? spec.structuredSurface : spec.paper;
    return Material(
        color: background,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: radius, side: BorderSide(color: spec.divider)),
        child: Padding(padding: padding, child: child));
  }
}

/// Semantic tones for a compact, non-interactive status label.
enum AppBadgeTone { neutral, active, success, warning }

/// Single-line value label for navigation, forms and status summaries.
class AppBadge extends StatelessWidget {
  const AppBadge(
      {super.key, required this.label, this.tone = AppBadgeTone.neutral});
  final String label;
  final AppBadgeTone tone;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final color = switch (tone) {
      AppBadgeTone.neutral => spec.secondaryText,
      AppBadgeTone.active => spec.workflowRunning,
      AppBadgeTone.success => spec.workflowSuccess,
      AppBadgeTone.warning => spec.workflowWarning,
    };
    return AnimatedContainer(
        duration: context.motionDuration(spec.core.motion.quick),
        curve: spec.core.motion.easeOut,
        padding: EdgeInsets.symmetric(horizontal: gap.xs, vertical: gap.xxs),
        decoration: BoxDecoration(
            color: tone == AppBadgeTone.neutral
                ? spec.structuredSurface
                : color.withValues(alpha: .09),
            borderRadius: BorderRadius.circular(spec.core.radius.sm)),
        child: Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.uiText(AppTextRole.micro, color: color)));
  }
}
