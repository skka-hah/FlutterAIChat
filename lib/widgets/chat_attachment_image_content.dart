import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../theme/app_motion.dart';
import '../theme/app_control_style.dart';
import '../models/chat/chat_attachment.dart';
import '../providers/chat_dependency_providers.dart';
import '../services/attachments/chat_attachment_image_source.dart';

/// Reuses decoded image providers until the last tile or viewer is disposed.
final _imageProvider =
    Provider.autoDispose.family<ImageProvider?, ChatAttachment>((ref, item) {
  final source = ChatAttachmentImageSource(
      item, ref.watch(chatAttachmentHostFileResolverProvider));
  if (source.bytes != null) return MemoryImage(source.bytes!);
  if (source.file != null) return FileImage(source.file!);
  return null;
});

/// Shared renderer for composer thumbnails, message groups and the viewer.
class ChatAttachmentImageContent extends ConsumerWidget {
  const ChatAttachmentImageContent({
    super.key,
    required this.attachment,
    required this.fit,
    this.width,
    this.height,
    this.invalidPlaceholder,
    this.loadingPlaceholder,
    this.decodeWidth,
    this.alignment = Alignment.center,
  });

  final ChatAttachment attachment;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? invalidPlaceholder;

  /// Optional placeholder shown until the image has a decoded first frame.
  final Widget? loadingPlaceholder;

  /// Physical pixel target for small previews. Full screen uses the original.
  final int? decodeWidth;
  final Alignment alignment;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(_imageProvider(attachment));
    final fallback = invalidPlaceholder ?? const InvalidImagePlaceholder();
    if (source == null) return fallback;
    return Image(
      image: decodeWidth == null
          ? source
          : ResizeImage(source,
              width: decodeWidth, policy: ResizeImagePolicy.fit),
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      frameBuilder: decodeWidth == null
          ? null
          : (context, child, frame, sync) {
              if (sync) return child;
              final motion =
                  Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
              if (loadingPlaceholder != null) {
                final current = frame == null ? loadingPlaceholder! : child;
                if (MediaQuery.disableAnimationsOf(context)) return current;
                return AnimatedSwitcher(
                  duration: motion.emphasized,
                  switchInCurve: motion.easeOut,
                  switchOutCurve: motion.easeIn,
                  layoutBuilder: (current, previous) => Stack(
                    children: [
                      for (final old in previous) Positioned.fill(child: old),
                      if (current != null) current,
                    ],
                  ),
                  child: current,
                );
              }
              return AnimatedOpacity(
                duration: context.motionDuration(motion.quick),
                opacity: frame == null ? 0 : 1,
                child:
                    frame == null ? const AspectRatio(aspectRatio: 1) : child,
              );
            },
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

class InvalidImagePlaceholder extends StatelessWidget {
  const InvalidImagePlaceholder({
    super.key,
    this.width,
    this.height,
    this.backgroundColor,
    this.iconColor,
    this.labelColor,
    this.iconSize = 24,
    this.label = '图片已失效',
  });

  final double? width;
  final double? height;
  final Color? backgroundColor;
  final Color? iconColor;
  final Color? labelColor;
  final double iconSize;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const ValueKey('invalid-image-placeholder'),
      width: width,
      height: height,
      color: backgroundColor ?? theme.colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            size: iconSize,
            color: iconColor ?? theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 6),
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                height: 1.2,
                color: labelColor ?? theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
