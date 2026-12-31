import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_compact_switch.dart';
import 'app_icon.dart';
import 'app_press_feedback.dart';

/// Unified settings and overview row aligned to its parent's margins.
///
/// Follows the clean paper-surface hierarchy: no decorative icon tiles,
/// clear typography weight separation, and a single trailing control or
/// disclosure indicator.
class AppSettingsRow extends StatelessWidget {
  const AppSettingsRow({
    super.key,
    required this.title,
    this.onTap,
    this.value,
    this.description,
    this.trailing,
    this.disclosureIcon = LucideIcons.chevronRight,
    this.padding,
  }) : assert(value == null || trailing == null);

  /// Setting or destination name.
  final String title;

  /// Short current value rendered next to the disclosure arrow.
  final String? value;

  /// Preview or supporting explanation beneath the title.
  final String? description;

  /// Custom trailing widget such as a switch, badge, or inline action.
  final Widget? trailing;

  /// Opens or toggles this row. Null hides the disclosure arrow.
  final VoidCallback? onTap;

  /// Disclosure indicator shown when [onTap] is provided.
  final IconData disclosureIcon;

  /// Optional internal padding when the host does not supply row margins.
  final EdgeInsetsGeometry? padding;

  /// Full-row toggle bound to a single [AppCompactSwitch] focus target.
  static Widget toggle({
    Key? key,
    required String title,
    required AppCompactSwitch trailing,
    String? description,
    EdgeInsetsGeometry? padding,
  }) {
    final change = trailing.onChanged;
    return MergeSemantics(
      key: key,
      child: AppPressFeedback(
        enabled: change != null,
        pressedScale: 1,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            excludeFromSemantics: true,
            canRequestFocus: false,
            highlightColor: Colors.transparent,
            onTap: change == null ? null : () => change(!trailing.value),
            child: AppSettingsRow(
              title: title,
              description: description,
              trailing: trailing,
              padding: padding,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final secondary = context.uiText(AppTextRole.body, color: spec.secondaryText);
    final radius = BorderRadius.circular(spec.core.radius.md);
    final interactive = onTap != null;

    final titleBlock = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: gap.xxs,
      children: [
        Text(title, style: context.uiText(AppTextRole.rowTitle)),
        if (description case final text? when text.isNotEmpty)
          Text(
            text,
            style: context.uiText(
              AppTextRole.caption,
              color: spec.secondaryText,
              height: 1.45,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );

    final arrow = interactive
        ? AppIcon(
            disclosureIcon,
            size: AppIconSize.md,
            color: spec.secondaryText,
          )
        : null;

    Widget rowContent;
    if (trailing != null) {
      rowContent = LayoutBuilder(builder: (context, constraints) {
        final fixedTrailing = switch (trailing) {
          AppCompactSwitch() || SizedBox(width: 0, height: 0) => true,
          _ => false,
        };
        final compact = !fixedTrailing &&
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(185);
        final detail = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: trailing!),
            if (arrow != null) ...[
              SizedBox(width: gap.xs),
              arrow,
            ],
          ],
        );
        if (compact) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap.xxs,
            children: [titleBlock, detail],
          );
        }
        return Row(
          spacing: gap.sm,
          children: [
            Expanded(child: titleBlock),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .48),
              child: detail,
            ),
          ],
        );
      });
    } else {
      rowContent = Row(
        spacing: gap.xs,
        children: [
          Expanded(child: titleBlock),
          if (value case final text?)
            Expanded(
              flex: 2,
              child: Text(
                text,
                textAlign: TextAlign.end,
                style: secondary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (arrow != null) arrow,
        ],
      );
    }

    final innerPadding = padding ??
        (description == null
            ? EdgeInsets.zero
            : EdgeInsets.only(top: gap.xxs, bottom: gap.sm));

    final body = Padding(
      key: interactive ? ValueKey('settings-row-action-$title') : null,
      padding: innerPadding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: rowContent,
        ),
      ),
    );

    if (!interactive) {
      return Semantics(
        button: true,
        enabled: false,
        child: KeyedSubtree(
          key: ValueKey('settings-row-display-$title'),
          child: body,
        ),
      );
    }

    return Semantics(
      button: true,
      enabled: true,
      child: AppPressFeedback(
        key: ValueKey('settings-row-shell-$title'),
        enabled: true,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            highlightColor: Colors.transparent,
            child: body,
          ),
        ),
      ),
    );
  }
}
