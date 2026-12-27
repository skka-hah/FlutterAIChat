import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/material.dart';

/// Compact choice for the diagnostic tools. The menu shows unabridged labels.
class DebugPicker<T extends Object> extends StatelessWidget {
  const DebugPicker({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  /// Name of the control, used by its tooltip and when nothing is selected.
  final String label;

  /// Currently displayed option, updated by the owning panel.
  final T? value;

  /// Full labels in display order, keyed by stable values.
  final Map<T, String> options;

  /// Set to null while a selection is being applied.
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final current = options[value] ?? label;
    final enabled = onChanged != null && options.isNotEmpty;
    final color = enabled ? spec.primaryText : spec.secondaryText;
    final radius = BorderRadius.circular(spec.core.radius.md);
    return Material(
      color: spec.structuredSurface,
      borderRadius: radius,
      child: PopupMenuButton<T>(
        tooltip: label,
        enabled: enabled,
        borderRadius: radius,
        popUpAnimationStyle: appMenuAnimation(context),
        position: PopupMenuPosition.under,
        onSelected: onChanged,
        itemBuilder: (context) => [
          for (final option in options.entries)
            PopupMenuItem(
              value: option.key,
              child: Semantics(
                selected: option.key == value,
                inMutuallyExclusiveGroup: true,
                child: Row(children: [
                  Expanded(
                      child: Text(option.value, style: context.uiType(14))),
                  SizedBox(width: gap.xs),
                  Icon(option.key == value ? Icons.check_rounded : null,
                      size: 18, color: spec.workflowRunning),
                ]),
              ),
            ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Padding(
            padding:
                EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xxs),
            child: Row(children: [
              Expanded(
                  child: Text(current,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(14,
                          color: color, weight: FontWeight.w500))),
              SizedBox(width: gap.xxs),
              Icon(Icons.keyboard_arrow_down, color: color, size: 17),
            ]),
          ),
        ),
      ),
    );
  }
}
