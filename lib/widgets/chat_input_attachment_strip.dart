import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_theme_spec.dart';
import 'animations/action_mark.dart';
import 'chat_document_attachment.dart';
import 'chat_attachment_image_content.dart';
import 'chat_attachment_image_preview_dialog.dart';
import 'shared/app_press_feedback.dart';

/// A single row of draft photos and documents. Long press to change the order.
class ChatInputAttachmentStrip extends StatelessWidget {
  const ChatInputAttachmentStrip(
      {super.key,
      required this.attachments,
      required this.onRemove,
      this.onRetry,
      this.onReorder});
  final List<ChatAttachment> attachments;
  final ValueChanged<ChatAttachment> onRemove;
  final ValueChanged<ChatAttachment>? onRetry;
  final ReorderCallback? onReorder;

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final gap = spec.core.spacing;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    const photoExtent = 76.0;
    // Offset the remove target so the center of a thumbnail always opens it.
    const photoSize = Size(2 * 44, photoExtent);
    final photos = attachments
        .where((item) => item.kind == ChatAttachmentKind.image)
        .toList();
    final documentSize = photos.length == attachments.length
        ? photoSize
        : ChatDocumentAttachment.composerSize(context);
    return SizedBox(
      key: const ValueKey('chat-input-attachment-strip'),
      height: documentSize.height,
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        scrollDirection: Axis.horizontal,
        itemCount: attachments.length,
        proxyDecorator: (child, _, animation) => reduceMotion
            ? child
            : ScaleTransition(
                scale: Tween(begin: 1.0, end: 1.04).animate(animation),
                child: child),
        onReorder: onReorder ?? (_, __) {},
        itemBuilder: (context, i) {
          final item = attachments[i];
          final document = item.kind == ChatAttachmentKind.document;
          final failedPhoto =
              !document && item.status == ChatAttachmentStatus.failed;
          final photoNumber = photos.indexOf(item) + 1;
          final removeButton = IconButton(
            tooltip:
                document ? '移除文档 ${item.fileName}' : '移除第 $photoNumber 张图片',
            onPressed: () => onRemove(item),
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: CircleAvatar(
              backgroundColor: document || failedPhoto
                  ? spec.paper
                  : spec.primaryText.withValues(alpha: .6),
              radius: 11,
              child: Icon(CupertinoIcons.xmark,
                  size: 14,
                  color: document || failedPhoto
                      ? spec.secondaryText
                      : spec.semantic.text.inverse),
            ),
          );
          return ReorderableDelayedDragStartListener(
            key: ValueKey(item.localId),
            index: i,
            enabled: onReorder != null,
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: document ? gap.xs : 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox.fromSize(
                  size: document ? documentSize : photoSize,
                  child: failedPhoto
                      ? _failedPhoto(spec, item, photoNumber, removeButton)
                      : Stack(
                          alignment: AlignmentDirectional.centerStart,
                          children: [
                            if (document)
                              ChatDocumentAttachment(
                                  attachment: item, compact: true)
                            else
                              SizedBox.square(
                                dimension: photoExtent,
                                child: _photo(
                                    context, spec, photos, item, photoNumber),
                              ),
                            Align(
                              alignment: document
                                  ? AlignmentDirectional.centerEnd
                                  : AlignmentDirectional.topEnd,
                              child: removeButton,
                            ),
                          ],
                        ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _failedPhoto(
      AppThemeSpec spec, ChatAttachment item, int number, Widget removeButton) {
    final retry = onRetry;
    return Material(
      color: spec.userBubbleSurface,
      borderRadius: BorderRadius.circular(spec.core.radius.md),
      clipBehavior: Clip.antiAlias,
      child: Row(children: [
        SizedBox.square(
          dimension: 44,
          child: retry == null
              ? Icon(CupertinoIcons.exclamationmark_triangle,
                  size: 18,
                  color: spec.workflowWarning,
                  semanticLabel: '第 $number 张图片处理失败')
              : IconButton(
                  key:
                      ValueKey('chat-input-attachment-preview-${item.localId}'),
                  tooltip: '重试第 $number 张图片',
                  onPressed: () => retry(item),
                  icon: Icon(CupertinoIcons.refresh,
                      color: spec.workflowWarning, size: 20),
                ),
        ),
        removeButton,
      ]),
    );
  }

  Widget _photo(BuildContext context, AppThemeSpec spec,
      List<ChatAttachment> photos, ChatAttachment item, int photoNumber) {
    final loading = item.status == ChatAttachmentStatus.preparing ||
        item.status == ChatAttachmentStatus.uploading;
    final thumbnail = ChatAttachmentImageContent(
      attachment: item,
      fit: BoxFit.cover,
      decodeWidth: 256,
      loadingPlaceholder: loading ? const SizedBox.expand() : null,
      invalidPlaceholder: loading
          ? const SizedBox.expand()
          : const InvalidImagePlaceholder(iconSize: 18),
    );
    return Material(
      color: spec.userBubbleSurface,
      borderRadius: BorderRadius.circular(spec.core.radius.md),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Hero(tag: 'draft-${item.localId}', child: thumbnail),
          if (loading)
            Semantics(
              container: true,
              label: '正在准备图片',
              child: const Center(
                child: ActionMark(
                    glyph: ActionGlyph.process, running: true, size: 20),
              ),
            ),
          AppPressFeedback(
            pressedScale: 1,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(spec.core.radius.md)),
            child: Material(
              type: MaterialType.transparency,
              child: Semantics(
                button: true,
                label: '查看第 $photoNumber 张图片',
                child: InkWell(
                  key:
                      ValueKey('chat-input-attachment-preview-${item.localId}'),
                  highlightColor: Colors.transparent,
                  focusColor: spec.workflowRunning.withValues(alpha: .28),
                  onTap: () => showChatAttachmentImagePreview(context, photos,
                      index: photoNumber - 1, origin: 'draft'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
