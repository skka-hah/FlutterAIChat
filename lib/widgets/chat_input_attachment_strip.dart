import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_theme_spec.dart';
import 'chat_document_attachment.dart';
import 'chat_attachment_image_content.dart';
import 'chat_attachment_image_preview_dialog.dart';

/// A single row of draft photos. Long press to change the send order.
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
    const extent = 76.0;
    return SizedBox(
        key: const ValueKey('chat-input-attachment-strip'),
        height: extent,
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
              final photos = attachments
                  .where((p) => p.kind == ChatAttachmentKind.image)
                  .toList();
              final failed = item.status == ChatAttachmentStatus.failed;
              final loading = item.status == ChatAttachmentStatus.preparing ||
                  item.status == ChatAttachmentStatus.uploading;
              // Upload progress owns the overlay even before a thumbnail exists.
              final thumbnail = ChatAttachmentImageContent(
                attachment: item,
                fit: BoxFit.cover,
                decodeWidth: 256,
                loadingPlaceholder: loading ? const SizedBox.expand() : null,
                invalidPlaceholder: loading
                    ? const SizedBox.expand()
                    : const InvalidImagePlaceholder(iconSize: 18),
              );
              return ReorderableDelayedDragStartListener(
                  key: ValueKey(item.localId),
                  index: i,
                  enabled: onReorder != null,
                  child: Padding(
                      padding: EdgeInsets.only(right: gap.xs),
                      child: SizedBox.square(
                          dimension: extent,
                          child: Stack(children: [
                            Positioned.fill(
                                child: ClipRRect(
                                    borderRadius: BorderRadius.circular(
                                        spec.core.radius.md),
                                    child: item.kind ==
                                            ChatAttachmentKind.document
                                        ? ChatDocumentAttachment(
                                            attachment: item, compact: true)
                                        : Material(
                                            color: spec.userBubbleSurface,
                                            child: InkWell(
                                              key: ValueKey(
                                                  'chat-input-attachment-preview-${item.localId}'),
                                              onTap: failed
                                                  ? () => onRetry?.call(item)
                                                  : () =>
                                                      showChatAttachmentImagePreview(
                                                          context, photos,
                                                          index: photos
                                                              .indexOf(item),
                                                          origin: 'draft'),
                                              child: failed
                                                  ? const Column(
                                                      mainAxisAlignment:
                                                          MainAxisAlignment
                                                              .center,
                                                      children: [
                                                          Icon(Icons
                                                              .refresh_rounded),
                                                          Text('重试')
                                                        ])
                                                  : Hero(
                                                      tag:
                                                          'draft-${item.localId}',
                                                      child: thumbnail),
                                            )))),
                            if (loading)
                              const Positioned.fill(
                                  child: IgnorePointer(
                                      child: Center(
                                          child: SizedBox.square(
                                              dimension: 20,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))))),
                            Positioned(
                                top: 0,
                                right: 0,
                                child: Semantics(
                                    button: true,
                                    label: '移除第 ${i + 1} 张图片',
                                    child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => onRemove(item),
                                        child: SizedBox.square(
                                            dimension: 36,
                                            child: Padding(
                                                padding:
                                                    EdgeInsets.all(gap.xxs),
                                                child: const Align(
                                                    alignment:
                                                        Alignment.topRight,
                                                    child: CircleAvatar(
                                                        backgroundColor:
                                                            Colors.black54,
                                                        radius: 11,
                                                        child: Icon(
                                                            Icons.close_rounded,
                                                            size: 15,
                                                            color: Colors
                                                                .white)))))))),
                          ]))));
            }));
  }
}
