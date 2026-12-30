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
import '../shared/app_bottom_sheet.dart';

const _personalityToolName = 'update_assistant_personality';

/// Authorization choices for the current page of the decision panel.
/// Presentation paths never replace the original invocation target.
class ToolConfirmationBottomBar extends StatefulWidget {
  const ToolConfirmationBottomBar({
    super.key,
    this.submission,
    this.onApprovalPointerDown,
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
    this.onApprovalPointerDown,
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

  /// Applied only to permission-granting buttons, never to refusal or browsing.
  final ValueChanged<PointerDownEvent>? onApprovalPointerDown;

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

  void _recordApprovalPress(PointerDownEvent event) {
    if (!_submitting) widget.onApprovalPointerDown?.call(event);
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final invocation = widget._invocation;
    final name = widget._toolName ?? invocation!.toolName;
    final title = resolveToolDisplayName(name);
    final isSkill = invocation?.toolName.trim() == 'create_skill';
    final isDelete = invocation?.toolName.trim() == 'Delete';
    final isPersonality = invocation?.toolName.trim() == _personalityToolName;
    final review = isSkill ? _readSkillReview(invocation!.arguments) : null;
    final personality =
        isPersonality ? _readPersonalityReview(invocation!.arguments) : null;
    final canApprove =
        (!isSkill || review != null) && (!isPersonality || personality != null);
    final allowOnce = canApprove ? _action(widget.onContinue) : null;
    final allowAlways = canApprove ? _action(widget.onContinueAndTrust) : null;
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
        if (review != null) ...[
          SizedBox(height: gap.md),
          _CreationReviewPanel(review: review, enabled: !_submitting),
        ] else if (personality != null) ...[
          SizedBox(height: gap.md),
          if (personality.isNotEmpty) ...[
            Text('本次将写入以下性格描述。',
                style: context.uiType(15, color: spec.secondaryText)),
            SizedBox(height: gap.sm),
          ],
          _PersonalityReviewPanel(text: personality),
        ] else if (!canApprove) ...[
          SizedBox(height: gap.md),
          const DecisionError('提案内容不完整。拒绝后可请助手重新生成。'),
        ] else if (!isDelete && summary.isNotEmpty) ...[
          SizedBox(height: gap.md),
          Text(summary, style: context.uiType(15, color: spec.secondaryText)),
        ],
        if (!isSkill &&
            !isPersonality &&
            path.isNotEmpty &&
            (isDelete || !summary.contains(path))) ...[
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
        if (isDelete) ...[
          SizedBox(height: gap.sm),
          Text('将永久删除此路径。若目标是目录，其中的内容也会删除。',
              style: context.uiType(14, color: spec.secondaryText)),
        ],
        SizedBox(
            height: review == null && personality == null ? gap.xl : gap.sm),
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
            Listener(
              onPointerDown: allowOnce == null ? null : _recordApprovalPress,
              child: FilledButton(
                onPressed: allowOnce,
                child: Text(switch (invocation?.toolName.trim()) {
                  'create_skill' => '确认创建',
                  'Delete' => '确认删除',
                  _ => '仅本次允许',
                }),
              ),
            ),
          ],
        ),
        if (!isSkill &&
            !isDelete &&
            invocation != null &&
            widget.onContinueAndTrust != null) ...[
          SizedBox(height: gap.md),
          Divider(height: 1, color: spec.divider),
          SizedBox(height: gap.xxs),
          Semantics(
            hint: isPersonality
                ? '以后小伴可以直接修改性格，可在设置撤销'
                : '以后在其他对话中也会自动执行此工具，可在设置撤销',
            child: Listener(
              onPointerDown: allowAlways == null ? null : _recordApprovalPress,
              child: TextButton(
                onPressed: allowAlways,
                child: Text('始终允许「$title」',
                    textAlign: TextAlign.center,
                    style: context.uiType(13, color: spec.secondaryText)),
              ),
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

typedef _SkillReview = ({String title, String description, String content});

_SkillReview? _readSkillReview(Map<String, dynamic> arguments) {
  final title = _nonEmptyString(arguments['name']);
  final description = _nonEmptyString(arguments['description']);
  final content = _nonEmptyString(arguments['instructions']);
  if (title == null || description == null || content == null) return null;
  return (title: title, description: description, content: content);
}

String? _nonEmptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

String? _readPersonalityReview(Map<String, dynamic> arguments) {
  final text = arguments['text'];
  final revision = _nonEmptyString(arguments['expectedRevision']);
  return text is String && revision != null ? text : null;
}

class _PersonalityReviewPanel extends StatelessWidget {
  const _PersonalityReviewPanel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    if (text.isEmpty) {
      return Text('本次修改将清空性格描述。',
          style: context.uiType(15, color: spec.secondaryText));
    }
    return Container(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .26),
      decoration: BoxDecoration(
        color: spec.structuredSurface,
        borderRadius: BorderRadius.circular(spec.core.radius.md),
      ),
      child: SingleChildScrollView(
        key: const ValueKey('assistant-personality-review'),
        primary: false,
        padding: EdgeInsets.all(spec.core.spacing.md),
        child: SelectableText(text, style: context.uiType(15)),
      ),
    );
  }
}

class _CreationReviewPanel extends StatelessWidget {
  const _CreationReviewPanel({required this.review, required this.enabled});

  final _SkillReview review;
  final bool enabled;

  Future<void> _openPreview(BuildContext context) async {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final gap = context.appThemeSpec.core.spacing;
    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      title: 'Skill 指令',
      body: Builder(builder: (context) {
        return ListView(
          padding: EdgeInsets.fromLTRB(gap.xl, gap.xs, gap.xl, gap.xl),
          children: [
            SelectableText(review.title, style: context.sectionTitle),
            SizedBox(height: gap.sm),
            SelectableText(review.description,
                style: context.uiType(14,
                    color: context.appThemeSpec.secondaryText)),
            SizedBox(height: gap.lg),
            Divider(height: 1, color: context.appThemeSpec.divider),
            SizedBox(height: gap.lg),
            SelectableText(review.content, style: context.uiType(15)),
          ],
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(review.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.sectionTitle),
        SizedBox(height: gap.xxs),
        Text(review.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.uiType(14, color: spec.secondaryText)),
        TextButton(
          onPressed: enabled ? () => _openPreview(context) : null,
          child: const Text('查看完整指令'),
        ),
      ],
    );
  }
}
