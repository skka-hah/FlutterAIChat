import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_press_feedback.dart';

/// A settings destination aligned to its parent's text and divider margins.
class AppSettingsRow extends StatelessWidget {
  const AppSettingsRow({
    super.key,
    required this.title,
    required this.onTap,
    this.value,
    this.description,
  }) : assert(value == null || description == null);

  /// Setting or destination name.
  final String title;

  /// Short current value next to the disclosure arrow.
  final String? value;

  /// Preview beneath the title when the current value needs more room.
  final String? description;

  /// Opens this row. A null action disables navigation and hides the arrow.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final secondary = context.uiType(14, color: spec.secondaryText);
    final radius = BorderRadius.circular(spec.core.radius.md);
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: AppPressFeedback(
        enabled: onTap != null,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            highlightColor: Colors.transparent,
            child: Padding(
              padding: description == null
                  ? EdgeInsets.zero
                  : EdgeInsets.only(top: gap.xxs, bottom: gap.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Row(
                  spacing: gap.xs,
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap.xxs,
                        children: [
                          Text(title,
                              style:
                                  context.uiType(15, weight: FontWeight.w500)),
                          if (description case final text?)
                            Text(text,
                                style: secondary.copyWith(height: 1.45),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                    if (value case final text?)
                      Expanded(
                        flex: 2,
                        child: Text(text,
                            textAlign: TextAlign.end,
                            style: secondary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis),
                      ),
                    if (onTap != null)
                      Icon(Icons.chevron_right_rounded,
                          size: 19, color: spec.secondaryText),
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
