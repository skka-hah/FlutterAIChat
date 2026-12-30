import 'package:ai_chat/services/chat_backends/chat_backend_contract.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/interaction/decision_submission.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/material.dart';

/// Shared action surface for backend-owned interactions that do not map to a
/// local tool confirmation or AskUserQuestion card.
class ChatBackendInteractionBottomBar extends StatefulWidget {
  const ChatBackendInteractionBottomBar({
    super.key,
    this.submission,
    this.onApprovalPointerDown,
    required this.interaction,
    required this.onAction,
  });

  /// Retain progress when the enclosing panel changes page or closes.
  final DecisionSubmission? submission;

  /// Lets the host cancel a repeated tap that landed on a new permission.
  final ValueChanged<PointerDownEvent>? onApprovalPointerDown;

  final ChatBackendPendingInteraction interaction;
  final Future<void> Function(String, Map<String, Object?>) onAction;

  @override
  State<ChatBackendInteractionBottomBar> createState() =>
      _ChatBackendInteractionBottomBarState();
}

class _ChatBackendInteractionBottomBarState
    extends State<ChatBackendInteractionBottomBar> {
  late final _local = DecisionSubmission((_) {
    if (mounted) setState(() {});
  });
  DecisionSubmission get _submission => widget.submission ?? _local;
  String? get _submitting => _submission.action;

  Future<void> _submit(String action) =>
      _submission.run(context, action, () => widget.onAction(action, const {}),
          failure: '无法提交远端交互');

  @override
  Widget build(BuildContext context) {
    final interaction = widget.interaction;
    if (interaction.reference.kind == 'approval') {
      return ToolConfirmationBottomBar.backend(
        submission: _submission,
        onApprovalPointerDown: widget.onApprovalPointerDown,
        toolName: interaction.reference.payload['toolName'] as String? ?? '工具',
        summary: interaction.prompt,
        onContinue: interaction.actions.contains('allow-once')
            ? () => widget.onAction('allow-once', const {})
            : null,
        onCancel: interaction.actions.contains('reject')
            ? () => widget.onAction('reject', const {})
            : null,
      );
    }
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(interaction.title,
              style: context.uiType(19, weight: FontWeight.w600)),
        ),
        if (interaction.prompt.trim().isNotEmpty) ...[
          SizedBox(height: spacing.xs),
          Text(interaction.prompt,
              style: context.uiType(14, color: colors.secondaryText)),
        ],
        SizedBox(height: spacing.lg),
        if (_submission.error case final error?) DecisionError(error),
        OverflowBar(
          alignment: MainAxisAlignment.end,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: spacing.xs,
          overflowSpacing: spacing.xs,
          children: [
            for (final action in interaction.actions)
              OutlinedButton(
                onPressed: _submitting == null ? () => _submit(action) : null,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Opacity(
                      opacity: action == _submitting ? 0 : 1,
                      child: Text(_actionLabel(action)),
                    ),
                    if (action == _submitting)
                      Semantics(
                        label: '正在提交决定',
                        liveRegion: true,
                        child: const ActionMark(
                            glyph: ActionGlyph.process, running: true),
                      ),
                  ],
                ),
              ),
          ],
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
