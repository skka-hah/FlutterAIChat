import 'package:ai_chat/services/chat_backends/chat_backend_contract.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';

/// Shared action surface for backend-owned interactions that do not map to a
/// local tool confirmation or AskUserQuestion card.
class ChatBackendInteractionBottomBar extends StatelessWidget {
  const ChatBackendInteractionBottomBar({
    super.key,
    required this.interaction,
    required this.onAction,
  });

  final ChatBackendPendingInteraction interaction;
  final Future<void> Function(String, Map<String, Object?>) onAction;

  Future<void> _submit(
    BuildContext context,
    String action, [
    Map<String, Object?> payload = const {},
  ]) async {
    try {
      await onAction(action, payload);
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法提交远端交互')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (interaction.reference.kind == 'approval') {
      return ToolConfirmationBottomBar.backend(
        toolName: interaction.reference.payload['toolName'] as String? ?? '工具',
        summary: interaction.prompt,
        onContinue: interaction.actions.contains('allow-once')
            ? () => _submit(context, 'allow-once')
            : null,
        onCancel: interaction.actions.contains('reject')
            ? () => _submit(context, 'reject')
            : null,
      );
    }
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(interaction.title,
            style: context.uiType(19, weight: FontWeight.w600)),
        if (interaction.prompt.trim().isNotEmpty) ...[
          SizedBox(height: spacing.xs),
          Text(interaction.prompt,
              style: context.uiType(14, color: colors.secondaryText)),
        ],
        SizedBox(height: spacing.lg),
        for (final action in interaction.actions)
          Padding(
            padding: EdgeInsets.only(bottom: spacing.xs),
            child: FilledButton.tonal(
              onPressed: () => _submit(context, action),
              child: Text(_actionLabel(action)),
            ),
          ),
      ],
    );
  }

  String _actionLabel(String action) => switch (action) {
        'allow-once' => '仅本次允许',
        'reject' => '拒绝',
        'cancel' => '取消',
        _ => action,
      };
}
