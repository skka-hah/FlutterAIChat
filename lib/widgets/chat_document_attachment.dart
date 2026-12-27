import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'shared/app_bottom_sheet.dart';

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
        ? '仅发送节选'
        : '${attachment.documentText.length} 字';
    final inset = compact ? gap.xs : gap.sm;
    final tile = Material(
      color: theme.userBubbleSurface,
      borderRadius: BorderRadius.circular(theme.core.radius.md),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showAppBottomSheet<void>(
            context: context,
            mode: AppBottomSheetMode.fixed80,
            title: attachment.fileName,
            subtitle: attachment.documentTruncated
                ? '内容过长，仅发送以下节选'
                : '发送提取的文字，不上传原文件',
            bodyPadding: EdgeInsets.all(gap.lg),
            body: SingleChildScrollView(
                child: SelectableText(attachment.documentText))),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
              inset, inset, compact ? _removeSlot : inset, inset),
          child: Row(
            mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.doc_text,
                  size: compact ? _iconSize : 20, color: theme.secondaryText),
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
      ),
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
