import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../shared/app_pressable.dart';

enum ReasoningSectionVariant {
  toolUseInline,
  finalAnswerCollapsible,
}

/// Secondary section for provider-returned visible reasoning.
class ReasoningSection extends StatefulWidget {
  final String text;
  final ReasoningSectionVariant variant;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;

  const ReasoningSection({
    super.key,
    required this.text,
    this.variant = ReasoningSectionVariant.toolUseInline,
    this.initiallyExpanded = true,
    this.onExpansionChanged,
  });

  @override
  State<ReasoningSection> createState() => _ReasoningSectionState();
}

class _ReasoningSectionState extends State<ReasoningSection> {
  late bool _isExpanded = widget.initiallyExpanded;

  @override
  void didUpdateWidget(covariant ReasoningSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initiallyExpanded != widget.initiallyExpanded &&
        oldWidget.variant != widget.variant) {
      _isExpanded = widget.initiallyExpanded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text.trim();
    if (text.isEmpty) return const SizedBox.shrink();

    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final motion = colors.core.motion;
    final duration = context.motionDuration(motion.quick);
    final collapsible =
        widget.variant == ReasoningSectionVariant.finalAnswerCollapsible;
    final expanded = !collapsible || _isExpanded;
    final heading = Row(children: [
      const ActionMark(glyph: ActionGlyph.thinking, running: false),
      SizedBox(width: spacing.xs),
      Flexible(
          child: Text('思考过程',
              style: context.uiType(13,
                  color: colors.secondaryText, weight: FontWeight.w500))),
      if (collapsible) ...[
        SizedBox(width: spacing.xxs),
        AnimatedRotation(
          turns: expanded ? .25 : 0,
          duration: duration,
          curve: motion.easeOut,
          child: Icon(LucideIcons.chevronRight,
              size: 18, color: colors.secondaryText),
        ),
      ],
    ]);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (collapsible)
          Semantics(
              button: true,
              expanded: expanded,
              child: AppPressable(
                borderRadius: BorderRadius.circular(colors.core.radius.sm),
                onTap: () {
                  setState(() => _isExpanded = !_isExpanded);
                },
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: heading,
                ),
              ))
        else
          heading,
        // Only animate explicit disclosure. Streaming text grows directly.
        TweenAnimationBuilder<double>(
          tween: Tween(end: expanded ? 1 : 0),
          duration: duration,
          curve: motion.easeOut,
          onEnd: () => widget.onExpansionChanged?.call(_isExpanded),
          builder: (context, fraction, child) => fraction == 0
              ? const SizedBox.shrink()
              : ClipRect(
                  child: Align(
                  alignment: Alignment.topLeft,
                  heightFactor: fraction,
                  child: child,
                )),
          child: Container(
            width: double.infinity,
            margin: EdgeInsets.only(
                top: collapsible ? 0 : spacing.xs, bottom: spacing.xs),
            padding: EdgeInsets.only(left: spacing.md),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(
                        color: colors.semantic.interaction.border,
                        width: colors.core.stroke.strong))),
            child: SelectableText(text,
                style: AppTypography.documentStyle(
                    context: context,
                    color: colors.secondaryText,
                    fontSize: 14,
                    height: 1.55)),
          ),
        ),
      ],
    );
  }
}
