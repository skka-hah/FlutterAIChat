import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_theme_context.dart';
import '../theme/app_control_style.dart';
import 'shared/app_bottom_sheet.dart';

/// Compact local preview of the exact document excerpt the planner will read.
class ChatDocumentAttachment extends StatelessWidget {
  const ChatDocumentAttachment(
      {super.key, required this.attachment, this.compact = false});
  final ChatAttachment attachment;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = context.appThemeSpec;
    final gap = theme.core.spacing;
    final subtitle = attachment.documentTruncated
        ? '仅发送节选'
        : '${attachment.documentText.length} 字';
    return Align(
        alignment: Alignment.centerRight,
        child: Material(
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
            child: Container(
              constraints: BoxConstraints(maxWidth: compact ? 76 : 260),
              padding: EdgeInsets.all(compact ? gap.xs : gap.sm),
              child: Flex(
                direction: compact ? Axis.vertical : Axis.horizontal,
                mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.description_outlined,
                      size: compact ? 18 : 24, color: theme.secondaryText),
                  SizedBox(width: gap.xs, height: gap.xxs),
                  Flexible(
                      flex: compact ? 0 : 1,
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: compact
                              ? CrossAxisAlignment.center
                              : CrossAxisAlignment.start,
                          children: [
                            Text(attachment.fileName,
                                style: context.uiType(compact ? 11 : 14,
                                    weight: FontWeight.w500),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1),
                            Text(subtitle,
                                style: context.uiType(compact ? 10 : 12,
                                    color: theme.secondaryText),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          ])),
                ],
              ),
            ),
          ),
        ));
  }
}
