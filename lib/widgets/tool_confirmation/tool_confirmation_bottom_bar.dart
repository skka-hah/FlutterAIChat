import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/chat_message.dart';
import '../../models/tool/tool_invocation.dart';
import '../../services/personal_task_service.dart';
import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/core/tool_display_names.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import '../interaction/decision_submission.dart';
import '../shared/app_bottom_sheet.dart';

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
    final creation = switch (invocation?.toolName.trim()) {
      'create_skill' => _CreationKind.skill,
      'create_personal_task' => _CreationKind.task,
      _ => null,
    };
    final review = creation?.readReview(invocation!.arguments);
    final canApprove = creation == null || review != null;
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
        ] else if (!canApprove) ...[
          SizedBox(height: gap.md),
          const DecisionError('提案内容不完整。拒绝后可请助手重新生成。'),
        ] else if (summary.isNotEmpty) ...[
          SizedBox(height: gap.md),
          Text(summary, style: context.uiType(15, color: spec.secondaryText)),
        ],
        if (creation == null && path.isNotEmpty && !summary.contains(path)) ...[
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
        SizedBox(height: review == null ? gap.xl : gap.sm),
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
              onPressed: canApprove ? _action(widget.onContinue) : null,
              child: Text(creation?.approvalLabel ?? '仅本次允许'),
            ),
          ],
        ),
        if (creation == null &&
            invocation != null &&
            widget.onContinueAndTrust != null) ...[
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

enum _CreationKind {
  skill('name', 'instructions', '确认创建', '查看完整指令', 'Skill 指令'),
  task('title', 'prompt', '确认安排', '查看完整任务', '任务内容');

  const _CreationKind(this.titleKey, this.contentKey, this.approvalLabel,
      this.previewLabel, this.contentLabel);

  final String titleKey;
  final String contentKey;
  final String approvalLabel;
  final String previewLabel;
  final String contentLabel;

  _CreationReview? readReview(Map<String, dynamic> arguments) {
    final title = _nonEmptyString(arguments[titleKey]);
    final content = _nonEmptyString(arguments[contentKey]);
    if (title == null || content == null) return null;
    switch (this) {
      case _CreationKind.skill:
        final description = _nonEmptyString(arguments['description']);
        if (description == null) return null;
        return (
          kind: this,
          title: title,
          subtitle: description,
          modelLabel: null,
          content: content,
        );
      case _CreationKind.task:
        final runAt = _nonEmptyString(arguments['runAt']);
        final instant = runAt == null ? null : DateTime.tryParse(runAt);
        if (instant == null || !instant.isUtc) return null;
        final local = instant.toLocal();
        final iso = local.toIso8601String().replaceFirst('T', ' ');
        final localTime =
            switch ((local.second, local.millisecond, local.microsecond)) {
          (0, 0, 0) => iso.substring(0, iso.lastIndexOf(':')),
          (_, 0, 0) => iso.substring(0, iso.indexOf('.')),
          _ => iso,
        };
        return (
          kind: this,
          title: title,
          subtitle: localTime,
          modelLabel: _nonEmptyString(arguments['modelLabel']),
          content: content,
        );
    }
  }

  static String? _nonEmptyString(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;
}

typedef _CreationReview = ({
  _CreationKind kind,
  String title,
  String subtitle,
  String? modelLabel,
  String content,
});

class _CreationReviewPanel extends StatelessWidget {
  const _CreationReviewPanel({required this.review, required this.enabled});

  final _CreationReview review;
  final bool enabled;

  Future<void> _openPreview(BuildContext context) async {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final gap = context.appThemeSpec.core.spacing;
    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      title: review.kind.contentLabel,
      body: Builder(builder: (context) {
        return ListView(
          padding: EdgeInsets.fromLTRB(gap.xl, gap.xs, gap.xl, gap.xl),
          children: [
            SelectableText(review.title, style: context.sectionTitle),
            SizedBox(height: gap.sm),
            _CreationReviewOverview(review: review),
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
        _CreationReviewOverview(review: review, compact: true),
        if (review.kind == _CreationKind.task) ...[
          SizedBox(height: gap.sm),
          Text(review.content,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(14, color: spec.secondaryText)),
        ],
        TextButton(
          onPressed: enabled ? () => _openPreview(context) : null,
          child: Text(review.kind.previewLabel),
        ),
      ],
    );
  }
}

class _CreationReviewOverview extends StatelessWidget {
  const _CreationReviewOverview({required this.review, this.compact = false});

  final _CreationReview review;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final style = context.uiType(14, color: spec.secondaryText);
    if (review.kind == _CreationKind.skill) {
      return compact
          ? Text(review.subtitle,
              maxLines: 2, overflow: TextOverflow.ellipsis, style: style)
          : SelectableText(review.subtitle, style: style);
    }
    final modelLabel = review.modelLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${review.subtitle}（本机时间）', style: style),
        Text(
          '可在计划时间后的 ${PersonalTaskService.executionWindow.inMinutes} 分钟内启动',
          style: style,
        ),
        if (modelLabel != null)
          Text('执行模型 $modelLabel',
              maxLines: compact ? 2 : null,
              overflow: compact ? TextOverflow.ellipsis : null,
              style: style),
      ],
    );
  }
}
