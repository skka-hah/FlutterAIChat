import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_typography.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_press_feedback.dart';

/// Present the same selectable text in the composer, history and file list.
Future<void> showConversationTextPreview(BuildContext context,
        {required String title, required String text, String? subtitle}) =>
    showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: title,
      subtitle: subtitle,
      body: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: context.appThemeSpec.core.spacing.xl,
          vertical: context.appThemeSpec.core.spacing.lg,
        ),
        child: SizedBox(
          width: double.infinity,
          child: SelectableText(
            text,
            style: AppTypography.documentStyle(
                context: context,
                color: context.appThemeSpec.primaryText,
                fontSize: 16,
                height: 25 / 16),
          ),
        ),
      ),
    );

/// The disclosure describes the actual text, including any truncation.
Future<void> showDocumentExcerpt(BuildContext context, ChatAttachment document,
        {required bool draft, String? title}) =>
    showConversationTextPreview(context,
        title: title ?? document.fileName,
        text: document.documentText,
        subtitle: draft
            ? document.documentTruncated
                ? '仅发送以下文字节选'
                : '发送提取的文字，不上传原文件'
            : document.documentTruncated
                ? '仅保留发送的文字节选'
                : '仅保留发送的提取文字');

/// Local preview of the exact document excerpt the planner will read.
class ChatDocumentAttachment extends StatelessWidget {
  const ChatDocumentAttachment(
      {super.key, required this.attachment, this.compact = false});

  /// The selected file and its locally extracted excerpt.
  final ChatAttachment attachment;

  /// Use the composer layout with a trailing slot for the remove action.
  final bool compact;

  static const _titleSize = 13.0;
  static const _detailSize = 11.0;
  static const _iconSize = 18.0;
  static const _removeSlot = 44.0;

  /// Keep the file name and excerpt warning legible at large system sizes.
  static Size composerSize(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(_titleSize);
    final detail = scaler.scale(_detailSize);
    final width =
        gap.xs * 2 + _iconSize + _removeSlot + math.max(96, title * 6);
    // Different fallback fonts round their baselines independently.
    final height = gap.xs * 2 + gap.xxs + (title + detail) * 1.4;
    return Size(width, math.max(76, height));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.appThemeSpec;
    final gap = theme.core.spacing;
    final subtitle = attachment.documentTruncated
        ? compact
            ? '仅发送节选'
            : '已发送节选'
        : '${attachment.documentText.length} 字';
    final inset = compact ? gap.xs : gap.sm;
    final tile = Material(
      color: theme.userBubbleSurface,
      borderRadius: BorderRadius.circular(theme.core.radius.md),
      clipBehavior: Clip.antiAlias,
      child: AppPressFeedback(
          pressedScale: 1,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(theme.core.radius.md)),
          child: InkWell(
            highlightColor: Colors.transparent,
            onTap: () =>
                showDocumentExcerpt(context, attachment, draft: compact),
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                  inset, inset, compact ? _removeSlot : inset, inset),
              child: Row(
                mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.doc_text,
                      size: compact ? _iconSize : 20,
                      color: theme.secondaryText),
                  SizedBox(width: gap.xs),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(attachment.fileName,
                            style: context.uiType(compact ? _titleSize : 14,
                                weight: FontWeight.w500),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1),
                        Text(subtitle,
                            style: context.uiType(compact ? _detailSize : 12,
                                color: attachment.documentTruncated
                                    ? theme.workflowWarning
                                    : theme.secondaryText),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )),
    );
    if (compact) {
      return SizedBox.fromSize(size: composerSize(context), child: tile);
    }
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: tile,
      ),
    );
  }
}
