import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';
import 'app_surface.dart';

/// One short contextual action or one option in a single-choice menu.
@immutable
class AppMenuItem<T extends Object> {
  const AppMenuItem({
    required this.value,
    required this.label,
    this.key,
    this.icon,
    this.description,
    this.enabled = true,
    this.destructive = false,
  });

  /// Value returned to the caller after an explicit selection.
  final T value;

  /// Stable identity of the complete hit target.
  final Key? key;

  /// Action or option name, also used by assistive technology.
  final String label;

  /// Use when the icon helps distinguish neighboring choices.
  final IconData? icon;

  /// Optional consequence of this choice, not a repetition of its name.
  final String? description;

  /// Disabled items remain visible and cannot receive keyboard focus.
  final bool enabled;

  /// Visually separate irreversible actions. Confirmation stays with the host.
  final bool destructive;
}

/// A single anchor with either an icon or a custom trigger.
class AppMenuButton<T extends Object> extends StatefulWidget {
  const AppMenuButton({
    super.key,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    this.icon,
    this.child,
    this.selectedValue,
    this.alignEnd = false,
  }) : assert((icon == null) != (child == null));

  /// Accessible name for the trigger and the popup.
  final String tooltip;

  /// One immutable snapshot is displayed for each opening.
  final List<AppMenuItem<T>> items;

  /// Null disables the entire trigger.
  final ValueChanged<T>? onSelected;

  /// Compact overflow button.
  final Widget? icon;

  /// Custom trigger content, e.g. a filter and a chevron.
  final Widget? child;

  /// Exclusive selection. Omit for direct actions.
  final T? selectedValue;

  /// Align a custom trigger at its trailing edge. Icons always use this.
  final bool alignEnd;

  @override
  State<AppMenuButton<T>> createState() => _AppMenuButtonState<T>();
}

class _AppMenuButtonState<T extends Object> extends State<AppMenuButton<T>> {
  bool _open = false;

  Future<void> _show() async {
    if (_open) return;
    final onSelected = widget.onSelected;
    setState(() => _open = true);
    try {
      final value = await showAppMenu<T>(
        context: context,
        semanticLabel: widget.tooltip,
        items: widget.items,
        selectedValue: widget.selectedValue,
        alignEnd: widget.alignEnd || widget.icon != null,
      );
      if (mounted && value != null && widget.onSelected != null) {
        onSelected?.call(value);
      }
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final enabled = widget.onSelected != null && widget.items.isNotEmpty;
    final action = enabled ? _show : null;
    final radius = BorderRadius.circular(spec.core.radius.md);
    return Semantics(
      expanded: _open,
      button: true,
      child: widget.icon != null
          ? AppPressFeedback(
              enabled: enabled,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: widget.tooltip,
                onPressed: action,
                style: IconButton.styleFrom(minimumSize: const Size.square(44))
                    .copyWith(
                        overlayColor:
                            AppPressFeedback.inklessOverlay(spec.primaryText)),
                icon: widget.icon!,
              ),
            )
          : Tooltip(
              message: widget.tooltip,
              child: AppPressFeedback(
                enabled: enabled,
                shape: RoundedRectangleBorder(borderRadius: radius),
                child: Material(
                  color: _open ? spec.structuredSurface : Colors.transparent,
                  borderRadius: radius,
                  child: InkWell(
                    borderRadius: radius,
                    highlightColor: Colors.transparent,
                    onTap: action,
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(minHeight: 44, minWidth: 44),
                      child: widget.child,
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Show a single-choice menu or an action list. Without a global pointer
/// position the anchor is the invoking control, including a settings row.
Future<T?> showAppMenu<T extends Object>({
  required BuildContext context,
  required String semanticLabel,
  required List<AppMenuItem<T>> items,
  Offset? globalPosition,
  T? selectedValue,
  bool alignEnd = true,
}) {
  if (items.isEmpty) return Future.value();
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final box = context.findRenderObject()! as RenderBox;
  final point =
      globalPosition == null ? null : overlay.globalToLocal(globalPosition);
  Rect measure() =>
      box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  var lastAnchor = point == null ? measure() : point & Size.zero;
  // Follow controls across window and keyboard changes. A long press stays
  // at its pointer position, including while the route is closing.
  Rect anchorBuilder() {
    if (point == null && box.attached && box.hasSize) lastAnchor = measure();
    return lastAnchor;
  }

  final motion = context.appThemeSpec.core.motion;
  return navigator.push<T>(_AppMenuRoute<T>(
    anchorBuilder: anchorBuilder,
    alignEnd: point == null
        ? alignEnd
        : (point.dx > overlay.size.width / 2) !=
            (Directionality.of(context) == TextDirection.rtl),
    label: semanticLabel,
    dismissLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    items: List.unmodifiable(items),
    selectedValue: selectedValue,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    duration: context.motionDuration(motion.quick),
    reverseDuration: context.motionDuration(motion.instant),
  ));
}

class _AppMenuRoute<T extends Object> extends PopupRoute<T> {
  _AppMenuRoute({
    required this.anchorBuilder,
    required this.alignEnd,
    required this.label,
    required this.dismissLabel,
    required this.items,
    required this.selectedValue,
    required this.themes,
    required this.duration,
    required this.reverseDuration,
  });

  final ValueGetter<Rect> anchorBuilder;
  final bool alignEnd;
  final String label;
  final String dismissLabel;
  final List<AppMenuItem<T>> items;
  final T? selectedValue;
  final CapturedThemes themes;
  final Duration duration;
  final Duration reverseDuration;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => dismissLabel;
  @override
  Duration get transitionDuration => duration;
  @override
  Duration get reverseTransitionDuration => reverseDuration;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    final enabled = items.where((item) => item.enabled);
    final initial =
        enabled.where((e) => e.value == selectedValue).firstOrNull ??
            enabled.firstOrNull;
    return themes.wrap(Builder(builder: (context) {
      final spec = context.appThemeSpec;
      final gap = spec.core.spacing;
      return AppMenuPanel(
        anchorBuilder: anchorBuilder,
        alignEnd: alignEnd,
        animation: animation,
        child: Semantics(
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: label,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  FocusScope.of(context).nextFocus(),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  FocusScope.of(context).previousFocus(),
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (isCurrent) navigator!.pop();
              },
            },
            child: IntrinsicWidth(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0 &&
                        items[i].destructive &&
                        !items[i - 1].destructive)
                      Divider(
                          height: gap.xs,
                          thickness: 1,
                          indent: gap.md,
                          endIndent: gap.md,
                          color: spec.divider),
                    AppMenuRow(
                      key: items[i].key,
                      label: items[i].label,
                      description: items[i].description,
                      icon: items[i].icon,
                      destructive: items[i].destructive,
                      selected: selectedValue == null
                          ? null
                          : items[i].value == selectedValue,
                      autofocus: identical(initial, items[i]),
                      onTap: !items[i].enabled
                          ? null
                          : () {
                              if (isCurrent) navigator!.pop(items[i].value);
                            },
                    ),
                  ]
                ],
              ),
            ),
          ),
        ),
      );
    }));
  }
}

/// Shared positioning and paper surface. Autocomplete reuses it in a
/// non-modal overlay so typing never transfers focus to a new route.
class AppMenuPanel extends StatelessWidget {
  const AppMenuPanel(
      {super.key,
      required this.anchorBuilder,
      required this.child,
      this.alignEnd = false,
      this.animation,
      this.preferredWidth});

  /// Returns the current trigger bounds in overlay coordinates at layout time.
  final ValueGetter<Rect> anchorBuilder;

  /// Align the trailing edge with the trigger.
  final bool alignEnd;

  /// Route progress. In-place overlays animate their initial appearance.
  final Animation<double>? animation;

  /// Autocomplete can use a wider reading column.
  final double? preferredWidth;

  /// Menu rows and navigation semantics.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final media = MediaQuery.of(context);
    final inset = EdgeInsets.fromLTRB(
      math.max(media.padding.left, media.viewInsets.left) + gap.md,
      math.max(media.padding.top, media.viewInsets.top) + gap.md,
      math.max(media.padding.right, media.viewInsets.right) + gap.md,
      math.max(media.padding.bottom, media.viewInsets.bottom) + gap.md,
    );
    return LayoutBuilder(builder: (context, limits) {
      final safe = inset.deflateRect(Offset.zero & limits.biggest);
      if (safe.isEmpty) return const SizedBox.shrink();
      final anchor = anchorBuilder();
      final above = (anchor.top - gap.xxs).clamp(safe.top, safe.bottom);
      final below = (anchor.bottom + gap.xxs).clamp(safe.top, safe.bottom);
      final up = above - safe.top > safe.bottom - below;
      final available = up ? above - safe.top : safe.bottom - below;
      final height = math.min(safe.height, math.max(available, 60.0));
      final width = math.min(safe.width, preferredWidth ?? 300.0);
      final minWidth = math.min(width, preferredWidth ?? 196.0);
      final right =
          alignEnd != (Directionality.of(context) == TextDirection.rtl);
      final origin = Alignment(right ? 1 : -1, up ? 1 : -1);
      final surface = ConstrainedBox(
        constraints: BoxConstraints(
            minWidth: minWidth, maxWidth: width, maxHeight: height),
        child: AppSurface(
          role: AppSurfaceRole.menu,
          padding: EdgeInsets.all(gap.md / 2),
          child: SingleChildScrollView(primary: false, child: child),
        ),
      );
      Widget transform(double progress, Widget? panel) => Opacity(
            opacity: progress,
            child: Transform.translate(
              offset: Offset(0, (up ? 1 : -1) * gap.xxs * (1 - progress)),
              child: Transform.scale(
                  alignment: origin, scale: .95 + .05 * progress, child: panel),
            ),
          );
      final animated = animation == null
          ? TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              curve: motion.easeOut,
              duration: context.motionDuration(motion.quick),
              builder: (_, t, panel) => transform(t, panel),
              child: surface,
            )
          : AnimatedBuilder(
              animation: animation!,
              builder: (_, panel) =>
                  transform(motion.easeOut.transform(animation!.value), panel),
              child: surface,
            );
      return CustomSingleChildLayout(
        delegate: _MenuPosition(safe, anchor, right, up ? above : below, up),
        child: animated,
      );
    });
  }
}

class _MenuPosition extends SingleChildLayoutDelegate {
  const _MenuPosition(this.safe, this.anchor, this.right, this.edge, this.up);
  final Rect safe;
  final Rect anchor;
  final bool right;
  final double edge;
  final bool up;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = right ? anchor.right - childSize.width : anchor.left;
    final y = up ? edge - childSize.height : edge;
    return Offset(
        x.clamp(safe.left, math.max(safe.left, safe.right - childSize.width)),
        y.clamp(safe.top, math.max(safe.top, safe.bottom - childSize.height)));
  }

  @override
  bool shouldRelayout(_MenuPosition old) =>
      old.safe != safe ||
      old.anchor != anchor ||
      old.right != right ||
      old.edge != edge ||
      old.up != up;
}

/// Aligned action, option or suggestion with one hit target and no empty icon rail.
class AppMenuRow extends StatelessWidget {
  const AppMenuRow(
      {super.key,
      required this.label,
      required this.onTap,
      this.description,
      this.icon,
      this.destructive = false,
      this.selected,
      this.autofocus = false});

  /// Visible primary label.
  final String label;

  /// Optional supporting text.
  final String? description;

  /// Optional leading glyph.
  final IconData? icon;

  /// Separate the destructive tone from disabled state.
  final bool destructive;

  /// Null for actions, true/false for mutually exclusive options.
  final bool? selected;

  /// Initial keyboard target within a popup.
  final bool autofocus;

  /// Unavailable actions are disabled for all input methods.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final active = selected == true;
    final enabled = onTap != null;
    final accent = spec.semantic.interaction.focus;
    final color = !enabled
        ? Theme.of(context).disabledColor
        : destructive
            ? spec.semantic.state.error
            : active
                ? accent
                : spec.primaryText;
    final radius = BorderRadius.circular(spec.core.radius.md);
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      inMutuallyExclusiveGroup: selected != null,
      child: AppPressFeedback(
        enabled: enabled,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        tintColor: destructive ? color : spec.actionInk,
        child: Material(
          color: active ? accent.withValues(alpha: .09) : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            autofocus: autofocus,
            canRequestFocus: enabled,
            onFocusChange: autofocus
                ? (focused) {
                    if (focused && context.mounted) {
                      Scrollable.ensureVisible(context,
                          alignmentPolicy:
                              ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
                    }
                  }
                : null,
            onTap: onTap,
            focusColor: (destructive ? color : accent).withValues(alpha: .10),
            hoverColor:
                (destructive ? color : spec.actionInk).withValues(alpha: .06),
            highlightColor: Colors.transparent,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding:
                  EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
              child: Row(children: [
                if (icon != null) ...[
                  AppIcon(icon!,
                      size: AppIconSize.md,
                      color: active || destructive || !enabled
                          ? color
                          : spec.secondaryText),
                  SizedBox(width: gap.md),
                ],
                Expanded(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(label,
                          style: context.uiText(AppTextRole.rowTitle,
                              color: color,
                              weight:
                                  active ? FontWeight.w600 : FontWeight.w500)),
                      if (description != null)
                        Text(description!,
                            style: context.uiText(AppTextRole.caption,
                                color: enabled ? spec.secondaryText : color)),
                    ])),
                if (selected != null) ...[
                  SizedBox(width: gap.md),
                  active
                      ? AppIcon(LucideIcons.check,
                          size: AppIconSize.md, color: color)
                      : const SizedBox(width: AppIconSize.md),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
