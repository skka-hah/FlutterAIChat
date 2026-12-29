import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';

import '../shared/app_compact_switch.dart';

/// Shared status row for the settings domain.
class SettingsRow extends StatefulWidget {
  final String title;
  final String? subtitle;
  final Widget trailing;
  final Widget? leading;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;

  /// Direction of the disclosure, used only when the row has an action.
  final IconData disclosureIcon;

  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.trailing,
    this.leading,
    this.padding,
    this.onTap,
    this.disclosureIcon = Icons.chevron_right_rounded,
  });

  /// Let the full row toggle the compact switch, with one focusable control.
  static Widget toggle({
    required String title,
    required AppCompactSwitch trailing,
    String? subtitle,
    Widget? leading,
  }) {
    final change = trailing.onChanged;
    return MergeSemantics(
      child: InkWell(
        excludeFromSemantics: true,
        canRequestFocus: false,
        onTap: change == null ? null : () => change(!trailing.value),
        child: SettingsRow(
          title: title,
          subtitle: subtitle,
          leading: leading,
          trailing: trailing,
        ),
      ),
    );
  }

  @override
  State<SettingsRow> createState() => _SettingsRowState();
}

class _SettingsRowState extends State<SettingsRow> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final motion = Theme.of(context).extension<AppMotion>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final isAction = widget.onTap != null;
    final rowPadding = widget.padding ??
        EdgeInsets.symmetric(horizontal: spacing.lg, vertical: spacing.xs);
    final title = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.title, style: context.uiType(14)),
        if (widget.subtitle != null) ...[
          SizedBox(height: spacing.xxs),
          Text(widget.subtitle!, style: context.captionStyle),
        ],
      ],
    );

    final content = LayoutBuilder(builder: (context, constraints) {
      // A switch or a disclosure alone has a fixed width. Keep it next to
      // the title at large type sizes and let only the text wrap.
      final fixedTrailing = switch (widget.trailing) {
        AppCompactSwitch() || SizedBox(width: 0, height: 0) => true,
        _ => false,
      };
      final compact = !fixedTrailing &&
          constraints.maxWidth < MediaQuery.textScalerOf(context).scale(185);
      final detail = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: widget.trailing),
          if (isAction) ...[
            SizedBox(width: spacing.xs),
            Icon(widget.disclosureIcon, size: 17, color: colors.secondaryText),
          ],
        ],
      );
      final label = compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [title, SizedBox(height: spacing.xxs), detail],
            )
          : Row(children: [
              Expanded(child: title),
              SizedBox(width: spacing.sm),
              ConstrainedBox(
                constraints:
                    BoxConstraints(maxWidth: constraints.maxWidth * .44),
                child: detail,
              ),
            ]);
      return Row(
        children: [
          if (widget.leading != null) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                color: isAction
                    ? colors.workflowRunning.withValues(alpha: .09)
                    : colors.structuredSurface,
                borderRadius: BorderRadius.circular(radius.md),
              ),
              child: SizedBox.square(
                dimension: 30,
                child: Center(
                    child: IconTheme(
                  data: IconThemeData(
                    size: 17,
                    color: isAction
                        ? colors.workflowRunning
                        : colors.secondaryText,
                  ),
                  child: widget.leading!,
                )),
              ),
            ),
            SizedBox(width: spacing.sm),
          ],
          Expanded(child: label),
        ],
      );
    });

    if (!isAction) {
      return ConstrainedBox(
        key: ValueKey('settings-row-display-${widget.title}'),
        constraints: const BoxConstraints(minHeight: 46),
        child: Padding(padding: rowPadding, child: content),
      );
    }

    return Semantics(
      button: true,
      child: AnimatedContainer(
        key: ValueKey('settings-row-shell-${widget.title}'),
        duration: context.motionDuration(motion.quick),
        curve: motion.easeOut,
        constraints: const BoxConstraints(minHeight: 46),
        decoration: BoxDecoration(
          color: colors.primaryText.withValues(
            alpha: _pressed ? 0.055 : 0,
          ),
          borderRadius: BorderRadius.circular(radius.lg),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(radius.lg),
            onHighlightChanged: (value) {
              if (_pressed != value) {
                setState(() {
                  _pressed = value;
                });
              }
            },
            child: Padding(
              key: ValueKey('settings-row-action-${widget.title}'),
              padding: rowPadding,
              child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: spacing.xl),
                  child: content),
            ),
          ),
        ),
      ),
    );
  }
}
