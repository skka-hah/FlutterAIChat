import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../theme/app_motion.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../models/chat/chat_attachment.dart';
import '../providers/chat_dependency_providers.dart';
import '../services/attachments/chat_attachment_image_source.dart';
import 'animations/action_mark.dart';

/// Lightweight feedback inside a host-sized photo slot before its first frame.
class ImageLoadingMark extends StatelessWidget {
  const ImageLoadingMark({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
        label: '正在载入图片',
        child: const Center(
          child: ActionMark(glyph: ActionGlyph.imageSearch, running: true),
        ),
      );
}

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
      frameBuilder: (context, child, frame, sync) {
        if (sync) return child;
        if (decodeWidth == null) {
          return frame == null
              ? loadingPlaceholder ?? const ImageLoadingMark()
              : child;
        }
        final current = frame == null
            ? loadingPlaceholder ??
                const AspectRatio(aspectRatio: 1, child: ImageLoadingMark())
            : child;
        if (MediaQuery.disableAnimationsOf(context)) return current;
        final motion =
            Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
        return AnimatedSwitcher(
          duration:
              loadingPlaceholder == null ? motion.quick : motion.emphasized,
          switchInCurve: motion.easeOut,
          switchOutCurve: motion.easeIn,
          layoutBuilder: (current, previous) => Stack(
            fit: StackFit.passthrough,
            children: [
              for (final old in previous)
                Positioned.fill(child: TickerMode(enabled: false, child: old)),
              if (current != null) current,
            ],
          ),
          child: current,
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
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing.xxs;
    final size = MediaQuery.textScalerOf(context).scale(12);
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('invalid-image-placeholder'),
        width: width,
        height: height,
        color: backgroundColor ?? spec.userBubbleSurface,
        child: LayoutBuilder(builder: (context, bounds) {
          // The file list has a 42-point thumbnail. Keep the accessible
          // description even when the visible label would not fit.
          final showLabel =
              bounds.maxHeight >= iconSize + size * 1.4 + gap * 3 &&
                  bounds.maxWidth >= label.characters.length * size + gap * 2;
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(LucideIcons.imageOff,
                  size: showLabel ? iconSize : iconSize.clamp(0, 18),
                  color: iconColor ?? spec.secondaryText),
              if (showLabel) ...[
                SizedBox(height: gap),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiType(12,
                        color: labelColor ?? spec.secondaryText)),
              ],
            ]),
          );
        }),
      ),
    );
  }
}
