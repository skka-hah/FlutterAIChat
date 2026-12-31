import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_native_glass.dart';
import 'app_press_feedback.dart';

/// Flat navigation control with a stable target and optional menu label.
class AppToolbarButton extends StatelessWidget {
  const AppToolbarButton({
    super.key,
    this.buttonKey,
    required this.tooltip,
    required this.onPressed,
    this.onLongPress,
    this.icon,
    this.label,
    this.secondary = false,
  }) : assert(icon != null || label != null);

  static const extent = 46.0;
  final Key? buttonKey;
  final String tooltip;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final IconData? icon;
  final String? label;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final enabled = onPressed != null;
    final foreground = secondary ? colors.secondaryText : colors.primaryText;
    final glassSymbol = label == null && AppFloatingGlassScope.isEnabled(context)
        ? AppNativeGlass.sfSymbolFor(icon)
        : null;
    if (glassSymbol != null) {
      return AppNativeGlassButton(
        key: buttonKey,
        tooltip: tooltip,
        symbol: glassSymbol,
        symbolSize: 16,
        color: foreground,
        extent: 44,
        onPressed: onPressed,
        onLongPress: enabled ? onLongPress : null,
      );
    }
    return SizedBox(
      height: extent,
      width: label == null ? extent : null,
      child: Tooltip(
        message: tooltip,
        triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
        child: AppPressFeedback(
          enabled: enabled,
          pressedScale: .96,
          tintColor: foreground,
          child: TextButton(
            key: buttonKey,
            onPressed: onPressed,
            onLongPress: enabled ? onLongPress : null,
            style: TextButton.styleFrom(
              animationDuration:
                  context.motionDuration(colors.core.motion.quick),
              foregroundColor: foreground,
              minimumSize: const Size.square(extent),
              padding: label == null
                  ? EdgeInsets.zero
                  : EdgeInsets.symmetric(horizontal: gap.xxs),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(colors.core.radius.md)),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ).copyWith(
                overlayColor: AppPressFeedback.inklessOverlay(foreground)),
            child: label == null
                ? AppIcon(icon!, size: AppIconSize.md)
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                        child: Text(label!,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                            style: context.uiText(AppTextRole.rowTitle))),
                    SizedBox(width: gap.xxs),
                    const AppIcon(LucideIcons.chevronDown,
                        size: AppIconSize.sm),
                  ]),
          ),
        ),
      ),
    );
  }
}
