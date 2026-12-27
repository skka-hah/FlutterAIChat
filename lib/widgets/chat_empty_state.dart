import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:flutter/material.dart';

import 'shared/app_press_feedback.dart';
import 'shared/app_surface.dart';

// Editable sentence starters. No model, tool or backend is selected here.
const _starters = [
  (label: '解释', prompt: '用一个生活中的例子帮我理解'),
  (label: '润色', prompt: '帮我把这段话改得更自然，保留原意。\n'),
  (label: '比较', prompt: '帮我比较以下选项的优缺点。\n'),
  (label: '计划', prompt: '帮我制定一个分步计划，我的目标是'),
];

/// Calm empty state shown before the conversation begins.
class ChatEmptyState extends StatelessWidget {
  /// Insets occupied by floating controls above and below the reading area.
  final EdgeInsets insets;

  /// Inserts a starter into an empty draft. Null hides the whole welcome group.
  final ValueChanged<String>? onSuggestionSelected;

  /// Whether a local model must be configured before chatting.
  final bool showModelSetupCallout;

  /// Opens the existing model configuration screen.
  final VoidCallback? onConfigureModel;

  const ChatEmptyState({
    super.key,
    this.insets = EdgeInsets.zero,
    this.onSuggestionSelected,
    this.showModelSetupCallout = false,
    this.onConfigureModel,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;

    final onSelect = onSuggestionSelected;
    // A single removal also clears accessibility focus and hit testing. Keeping
    // the title on its own would move it into the space the buttons occupied.
    if (!showModelSetupCallout && onSelect == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: insets,
      child: Align(
        alignment: const Alignment(0, -.10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.symmetric(
              horizontal: spacing.lg,
              vertical: spacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showModelSetupCallout)
                  AppSurface(
                    child: Padding(
                      padding: EdgeInsets.all(spacing.xl),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '先配置 API Key 与模型',
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(
                                  color: colors.primaryText,
                                  fontWeight: FontWeight.w600,
                                  height: 1.12,
                                ),
                          ),
                          SizedBox(height: spacing.sm),
                          Text(
                            '选择服务商并添加模型，就可以开始对话。',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: colors.secondaryText,
                                  height: 1.55,
                                ),
                          ),
                          SizedBox(height: spacing.lg),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton(
                                  onPressed: onConfigureModel,
                                  child: const Text('去配置模型'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                else ...[
                  Text(
                    '今天想聊点什么？',
                    textAlign: TextAlign.center,
                    style: context.uiType(23, weight: FontWeight.w600),
                  ),
                  SizedBox(height: spacing.xl),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: spacing.xs,
                    runSpacing: spacing.xxs,
                    children: [
                      for (final starter in _starters)
                        _SuggestionChip(
                          label: starter.label,
                          onTap: () => onSelect!(starter.prompt),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = Theme.of(context).extension<AppThemeSpec>()!;
    return AppPressFeedback(
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          backgroundColor: spec.userBubbleSurface,
          foregroundColor: spec.primaryText,
          textStyle: context.uiType(14),
          shape: const StadiumBorder(),
          minimumSize: const Size(56, 36),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          padding: EdgeInsets.symmetric(horizontal: spec.core.spacing.md),
        ),
        child: Text(label),
      ),
    );
  }
}
