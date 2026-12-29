import 'package:flutter/material.dart';

import '../theme/app_theme_context.dart';

/// Scroll long consequences independently so cancel and confirm stay reachable.
class ConfirmDialog extends StatelessWidget {
  /// Action and object being confirmed.
  final String title;

  /// Consequences the user should review before proceeding.
  final String content;

  /// Label for the initially focused safe action.
  final String cancelText;

  /// Label for the explicit action, such as 删除.
  final String confirmText;

  /// Called only when the user confirms the current dialog.
  final VoidCallback? onConfirm;

  /// 确认按钮底色。默认走主题的 `state.error`（破坏性确认场景）。
  /// 调用方需要中性确认时可显式传入 `colors.semantic.state.success` 等 token。
  final Color? confirmColor;

  const ConfirmDialog({
    super.key,
    required this.title,
    required this.content,
    this.cancelText = '取消',
    this.confirmText = '确认',
    this.onConfirm,
    this.confirmColor,
  });

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    void close({required bool confirmed}) {
      // A second tap during the exit transition must not pop the page below.
      if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
      Navigator.of(context).pop();
      if (confirmed) onConfirm?.call();
    }

    return AlertDialog(
      scrollable: true,
      titlePadding: EdgeInsets.fromLTRB(gap.xl, gap.xl, gap.xl, 0),
      title: Semantics(header: true, child: Text(title)),
      contentPadding: EdgeInsets.fromLTRB(gap.xl, gap.xs, gap.xl, gap.lg),
      content: Text(content),
      actionsPadding: EdgeInsets.fromLTRB(gap.xl, gap.xxs, gap.xl, gap.lg),
      actionsOverflowButtonSpacing: gap.xs,
      actions: <Widget>[
        OutlinedButton(
          autofocus: true,
          // Keep the initial focus visible without using a danger-like accent.
          style: ButtonStyle(
            foregroundColor: WidgetStatePropertyAll(spec.primaryText),
            side: WidgetStateProperty.resolveWith((states) =>
                states.contains(WidgetState.focused)
                    ? BorderSide(
                        color: spec.semantic.text.tertiary,
                        width: spec.core.stroke.strong)
                    : null),
          ),
          onPressed: () => close(confirmed: false),
          child: Text(cancelText),
        ),
        FilledButton(
          onPressed: () => close(confirmed: true),
          style: FilledButton.styleFrom(
            backgroundColor: confirmColor ?? spec.semantic.state.error,
            foregroundColor: spec.semantic.text.inverse,
          ),
          child: Text(confirmText),
        ),
      ],
    );
  }
}
