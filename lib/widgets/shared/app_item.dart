import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';

/// Directory entry with an optional inline status and a wrapping summary.
/// The caller owns navigation and the enclosing group surface.
class AppItem extends StatefulWidget {
  const AppItem({
    super.key,
    required this.title,
    this.onTap,
    this.leading,
    this.status,
    this.description,
    this.trailing,
  });

  /// Primary identity of this entry.
  final String title;

  /// Opens the entry. Leave null for a read-only item.
  final VoidCallback? onTap;

  /// Optional emblem aligned with the whole text block.
  final Widget? leading;

  /// Short status that wraps independently of the title.
  final Widget? status;

  /// Supporting text, allowed to grow at large font sizes.
  final String? description;

  /// Optional end adornment in place of the standard disclosure arrow.
  final Widget? trailing;

  @override
  State<AppItem> createState() => _AppItemState();
}

class _AppItemState extends State<AppItem> {
  bool _pressed = false;

  @override
  void didUpdateWidget(AppItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null || widget.trailing != null) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final interactive = widget.onTap != null;
    final arrow = widget.trailing == null && interactive;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    return Semantics(
      button: interactive,
      child: AppPressFeedback(
        enabled: interactive,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: radius,
            highlightColor: Colors.transparent,
            onHighlightChanged:
                arrow ? (down) => setState(() => _pressed = down) : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding:
                    EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.sm),
                child: Row(
                  children: [
                    if (widget.leading case final leading?) ...[
                      leading,
                      SizedBox(width: gap.sm),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap.xxs,
                        children: [
                          Wrap(
                            spacing: gap.sm,
                            runSpacing: gap.xxs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(widget.title,
                                  style: context.uiType(15,
                                      weight: FontWeight.w600)),
                              if (widget.status case final status?) status,
                            ],
                          ),
                          if (widget.description case final description?)
                            Text(description,
                                style: context.uiType(13,
                                    color: spec.secondaryText)),
                        ],
                      ),
                    ),
                    if (widget.trailing != null || arrow)
                      SizedBox(width: gap.xs),
                    if (widget.trailing case final trailing?)
                      trailing
                    else if (arrow)
                      AnimatedSlide(
                        offset: _pressed &&
                                !MediaQuery.disableAnimationsOf(context)
                            ? Offset(
                                Directionality.of(context) == TextDirection.rtl
                                    ? -.12
                                    : .12,
                                0)
                            : Offset.zero,
                        duration: context.motionDuration(
                            _pressed ? motion.instant : motion.quick),
                        curve: motion.easeOut,
                        child: AppIcon(LucideIcons.chevronRight,
                            size: AppIconSize.md, color: spec.secondaryText),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
