import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/chat/chat_attachment.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_spec.dart';
import 'chat_attachment_image_content.dart';
import 'chat_attachment_image_preview_dialog.dart';
import 'shared/app_press_feedback.dart';

/// One reading unit for an ordered set of photos, without nested scrolling.
class ChatMessageImageAttachments extends StatelessWidget {
  const ChatMessageImageAttachments(
      {super.key,
      required this.attachments,
      this.generationDetails,
      this.loadingPlaceholder,
      this.alignment = Alignment.centerRight});
  final List<ChatAttachment> attachments;
  final Alignment alignment;

  /// Shown only when the reader requests details for a generated image.
  final Widget? generationDetails;

  /// Keeps a single generated image at its requested size until decoding ends.
  final Widget? loadingPlaceholder;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final gap = spec.core.spacing;
    final incoming = alignment == Alignment.centerLeft;
    final total = attachments.length;
    final origin = incoming ? 'result' : 'sent';
    return Align(
        key: const ValueKey('chat-message-image-attachments-align'),
        alignment: alignment,
        child: LayoutBuilder(builder: (context, box) {
          // Leave room for the caption on short landscape screens.
          final limit =
              (MediaQuery.sizeOf(context).height * .72).clamp(300.0, 520.0);
          final width = math.min(
              box.maxWidth * (incoming ? 1 : .84), incoming ? limit : 360.0);
          Widget tile(int i) {
            final item = attachments[i];
            final more = i == 3 && total > 4;
            final image = ChatAttachmentImageContent(
                attachment: item,
                loadingPlaceholder: total == 1 ? loadingPlaceholder : null,
                width: width,
                fit: BoxFit.cover,
                alignment: total == 1 ? Alignment.topCenter : Alignment.center,
                decodeWidth: (width *
                        MediaQuery.devicePixelRatioOf(context) *
                        (total == 1 ? 1 : .65))
                    .ceil(),
                invalidPlaceholder: InvalidImagePlaceholder(
                    width: width, height: total == 1 ? width * .6 : null));
            // Keep keyboard focus and press feedback above opaque pixels.
            final preview = Semantics(
              key: ValueKey('chat-message-attachment-preview-${item.localId}'),
              button: true,
              label: more ? '查看全部 $total 张图片' : '第 ${i + 1} 张，共 $total 张',
              child: Stack(
                fit: total == 1 ? StackFit.loose : StackFit.expand,
                children: [
                  Hero(tag: '$origin-${item.localId}', child: image),
                  Positioned.fill(
                    child: AppPressFeedback(
                      pressedScale: 1,
                      shape: const RoundedRectangleBorder(),
                      child: Material(
                        color: more
                            ? Theme.of(context)
                                .colorScheme
                                .scrim
                                .withValues(alpha: .54)
                            : Colors.transparent,
                        child: InkWell(
                          highlightColor: Colors.transparent,
                          focusColor:
                              spec.workflowRunning.withValues(alpha: .28),
                          onTap: () => showChatAttachmentImagePreview(
                              context, attachments,
                              index: i,
                              origin: origin,
                              generationDetails: generationDetails),
                          child: more
                              ? Center(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: ExcludeSemantics(
                                      child: Text('+${total - 4}',
                                          style: context.uiText(
                                              AppTextRole.heroTitle,
                                              color: spec.semantic.text.inverse,
                                              weight: FontWeight.w600)),
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
            // Sent photos keep the surrounding user message's long-press menu.
            return incoming
                ? PhotoActions(
                    photo: item,
                    thumbnail: preview,
                    generationDetails: generationDetails)
                : preview;
          }

          final seam = gap.xxs;
          Widget pair(int a, int b) =>
              Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: tile(a)),
                SizedBox(width: seam),
                Expanded(child: tile(b))
              ]);
          final layout = switch (total) {
            1 => ConstrainedBox(
                constraints:
                    BoxConstraints(maxHeight: math.min(620, width * 1.78)),
                child: tile(0)),
            2 => AspectRatio(aspectRatio: 1.7, child: pair(0, 1)),
            3 => AspectRatio(
                aspectRatio: 1.32,
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 3, child: tile(0)),
                      SizedBox(width: seam),
                      Expanded(
                          flex: 2,
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: tile(1)),
                                SizedBox(height: seam),
                                Expanded(child: tile(2))
                              ]))
                    ])),
            _ => AspectRatio(
                aspectRatio: 1.15,
                child: Column(children: [
                  Expanded(child: pair(0, 1)),
                  SizedBox(height: seam),
                  Expanded(child: pair(2, 3))
                ])),
          };
          return SizedBox(
              key: const ValueKey('chat-message-image-attachments'),
              width: width,
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(spec.core.radius.lg),
                  child: ColoredBox(
                      color: spec.userBubbleSurface, child: layout)));
        }));
  }
}
