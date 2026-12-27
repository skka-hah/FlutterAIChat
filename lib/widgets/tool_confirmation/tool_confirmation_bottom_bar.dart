import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/chat_message.dart';
import '../../models/tool/tool_invocation.dart';
import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/core/tool_display_names.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import '../interaction/decision_submission.dart';

/// Authorization choices for the current page of the decision panel.
/// Presentation paths never replace the original invocation target.
class ToolConfirmationBottomBar extends StatefulWidget {
  const ToolConfirmationBottomBar({
    super.key,
    this.submission,
    required ChatMessage message,
    required ToolInvocation invocation,
    this.onContinue,
    this.onCancel,
    this.onContinueAndTrust,
  })  : _message = message,
        _invocation = invocation,
        _toolName = null,
        _summary = null;

  /// Uses backend-provided context and only offers decisions the backend supports.
  const ToolConfirmationBottomBar.backend({
    super.key,
    this.submission,
    required String toolName,
    required String summary,
    required this.onContinue,
    required this.onCancel,
  })  : _message = null,
        _invocation = null,
        _toolName = toolName,
        _summary = summary,
        onContinueAndTrust = null;

  /// Retain progress when the enclosing panel changes page or closes.
  final DecisionSubmission? submission;

  final ChatMessage? _message;
  final ToolInvocation? _invocation;
  final String? _toolName;
  final String? _summary;
  final FutureOr<void> Function()? onContinue;
  final FutureOr<void> Function()? onCancel;
  final FutureOr<void> Function()? onContinueAndTrust;

  @override
  State<ToolConfirmationBottomBar> createState() =>
      _ToolConfirmationBottomBarState();
}

class _ToolConfirmationBottomBarState extends State<ToolConfirmationBottomBar> {
  late final _local = DecisionSubmission((_) {
    if (mounted) setState(() {});
  });
  DecisionSubmission get _submission => widget.submission ?? _local;
  bool get _submitting => _submission.action != null;

  VoidCallback? _action(FutureOr<void> Function()? callback) {
    if (callback == null || _submitting) return null;
    return () =>
        _submission.run(context, 'approval', callback, failure: '无法提交决定，请重试');
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final invocation = widget._invocation;
    final name = widget._toolName ?? invocation!.toolName;
    final title = resolveToolDisplayName(name);
    final invocationSummary = invocation?.summary.trim();
    final summary = widget._summary ??
        displayToolPathReferences(
          (invocationSummary ?? '').isEmpty
              ? widget._message!.text.trim()
              : invocationSummary!,
          invocation!.arguments,
        );
    final target = invocation?.arguments['file_path'];
    final path = target is String ? workspaceDisplayPath(target) : '';
    final glyph = toolActionGlyph(name);
    final ink = glyph == ActionGlyph.delete
        ? spec.semantic.state.error
        : spec.workflowWarning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: ink.withValues(alpha: .10),
            child: ActionMark(
              glyph: glyph,
              running: _submitting,
              color: ink,
            ),
          ),
          SizedBox(width: gap.sm),
          Expanded(
              child: Semantics(
            header: true,
            child:
                Text(title, style: context.uiType(19, weight: FontWeight.w600)),
          )),
        ]),
        if (summary.isNotEmpty) ...[
          SizedBox(height: gap.md),
          Text(summary, style: context.uiType(15, color: spec.secondaryText)),
        ],
        if (path.isNotEmpty && !summary.contains(path)) ...[
          SizedBox(height: gap.md),
          Container(
            padding: EdgeInsets.all(gap.md),
            decoration: BoxDecoration(
              color: spec.structuredSurface,
              borderRadius: BorderRadius.circular(spec.core.radius.md),
            ),
            child:
                Text(path, style: context.uiType(14, weight: FontWeight.w500)),
          ),
        ],
        SizedBox(height: gap.xl),
        if (_submission.error case final error?) DecisionError(error),
        OverflowBar(
          alignment: MainAxisAlignment.end,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: gap.xs,
          overflowSpacing: gap.xs,
          children: [
            OutlinedButton(
              onPressed: _action(widget.onCancel),
              child: const Text('拒绝'),
            ),
            FilledButton(
              onPressed: _action(widget.onContinue),
              child: const Text('仅本次允许'),
            ),
          ],
        ),
        if (invocation != null && widget.onContinueAndTrust != null) ...[
          SizedBox(height: gap.md),
          Divider(height: 1, color: spec.divider),
          SizedBox(height: gap.xxs),
          Semantics(
            hint: '以后在其他对话中也会自动执行此工具，可在设置撤销',
            child: TextButton(
              onPressed: _action(widget.onContinueAndTrust),
              child: Text('始终允许「$title」',
                  textAlign: TextAlign.center,
                  style: context.uiType(13, color: spec.secondaryText)),
            ),
          ),
        ],
        if (_submitting)
          Semantics(
            liveRegion: true,
            child: Text('正在提交决定',
                textAlign: TextAlign.center, style: context.captionStyle),
          ),
      ],
    );
  }
}
