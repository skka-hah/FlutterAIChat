import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_theme_spec.dart';
import 'animations/action_mark.dart';
import 'chat_document_attachment.dart';
import 'chat_attachment_image_content.dart';
import 'chat_attachment_image_preview_dialog.dart';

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
    const photoExtent = 76.0;
    // Offset the remove target so the center of a thumbnail always opens it.
    final photoSize = Size(photoExtent + gap.md, photoExtent);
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
        proxyDecorator: (child, _, animation) => ScaleTransition(
            scale: Tween(begin: 1.0, end: 1.04).animate(animation),
            child: child),
        onReorder: onReorder ?? (_, __) {},
        itemBuilder: (context, i) {
          final item = attachments[i];
          final document = item.kind == ChatAttachmentKind.document;
          final removeButton = IconButton(
            tooltip: document ? '移除文档 ${item.fileName}' : '移除第 ${i + 1} 张图片',
            onPressed: () => onRemove(item),
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: CircleAvatar(
              backgroundColor: document
                  ? spec.paper
                  : spec.primaryText.withValues(alpha: .6),
              radius: 11,
              child: Icon(CupertinoIcons.xmark,
                  size: 14,
                  color: document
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
                  child: Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      if (document)
                        ChatDocumentAttachment(attachment: item, compact: true)
                      else
                        SizedBox.square(
                          dimension: photoExtent,
                          child: _photo(context, spec, photos, item),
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

  Widget _photo(BuildContext context, AppThemeSpec spec,
      List<ChatAttachment> photos, ChatAttachment item) {
    final failed = item.status == ChatAttachmentStatus.failed;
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
      child: InkWell(
        key: ValueKey('chat-input-attachment-preview-${item.localId}'),
        onTap: failed
            ? () => onRetry?.call(item)
            : () => showChatAttachmentImagePreview(context, photos,
                index: photos.indexOf(item), origin: 'draft'),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (failed)
              const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [Icon(Icons.refresh_rounded), Text('重试')],
              )
            else
              Hero(tag: 'draft-${item.localId}', child: thumbnail),
            if (loading)
              Semantics(
                label: '正在准备图片',
                child: const Center(
                  child: ActionMark(
                      glyph: ActionGlyph.process, running: true, size: 20),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
