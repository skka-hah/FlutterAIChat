import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../models/chat/chat_attachment.dart';
import '../providers/chat_dependency_providers.dart';
import '../services/attachments/chat_attachment_image_source.dart';
import '../theme/app_motion.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'chat_attachment_image_content.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_menu.dart';

/// Opens an immutable snapshot so page indices survive draft changes.
Future<void> showChatAttachmentImagePreview(
  BuildContext context,
  List<ChatAttachment> photos, {
  required int index,
  required String origin,
  Widget? generationDetails,
}) {
  final motion = Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
  return Navigator.of(context).push<void>(PageRouteBuilder<void>(
    opaque: false,
    transitionDuration: context.motionDuration(motion.standard),
    reverseTransitionDuration: context.motionDuration(motion.quick),
    pageBuilder: (_, __, ___) =>
        _Gallery(List.unmodifiable(photos), index, origin, generationDetails),
    transitionsBuilder: (_, animation, __, child) =>
        FadeTransition(opacity: animation, child: child),
  ));
}

enum _PhotoAction { save, share, details }

/// Offers the same actions on a result thumbnail and in the full-screen viewer.
class PhotoActions extends ConsumerStatefulWidget {
  const PhotoActions(
      {super.key, required this.photo, this.thumbnail, this.generationDetails,
      this.iconColor = Colors.white});
  final ChatAttachment photo;

  /// Contrast against the gallery overlay or the conversation file list.
  final Color iconColor;

  /// Long-press target. Without a thumbnail, render a compact overflow button.
  final Widget? thumbnail;

  /// Optional metadata for images produced by the same tool call.
  final Widget? generationDetails;
  @override
  ConsumerState<PhotoActions> createState() => _PhotoActionsState();
}

class _PhotoActionsState extends ConsumerState<PhotoActions> {
  bool _busy = false;
  Future<void> _open([Offset? position]) async {
    if (_busy) return;
    final photo = widget.photo;
    final details = widget.generationDetails;
    final box = context.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final anchor =
        position ?? box.localToGlobal(box.size.bottomRight(Offset.zero));
    final action = await showMenu<_PhotoAction>(
      context: context,
      position: RelativeRect.fromSize(
          overlay.globalToLocal(anchor) & Size.zero, overlay.size),
      popUpAnimationStyle: appMenuAnimation(context),
      items: [
        appMenuItem(context,
            value: _PhotoAction.save,
            icon: Icons.download_rounded,
            label: '保存到相册'),
        appMenuItem(context,
            value: _PhotoAction.share,
            icon: Icons.ios_share_rounded,
            label: '分享'),
        if (details != null)
          appMenuItem(context,
              value: _PhotoAction.details,
              icon: Icons.tune_rounded,
              label: '生成详情'),
      ],
    );
    if (!mounted || action == null || _busy) return;
    if (action == _PhotoAction.details) {
      final gap = context.appThemeSpec.core.spacing;
      await showAppBottomSheet<void>(
        context: context,
        mode: AppBottomSheetMode.adaptive,
        title: '生成详情',
        body: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.xl),
          child: SelectionArea(child: details!),
        ),
      );
      return;
    }
    final share = action == _PhotoAction.share;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String? message;
    try {
      if (share) {
        final source = ChatAttachmentImageSource(
            photo, ref.read(chatAttachmentHostFileResolverProvider));
        final file = source.bytes != null
            ? XFile.fromData(source.bytes!,
                mimeType: photo.mimeType, name: photo.fileName)
            : XFile(source.file!.path, mimeType: photo.mimeType);
        final result = await SharePlus.instance.share(ShareParams(
            files: [file],
            fileNameOverrides: [photo.fileName],
            sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size));
        if (result.status == ShareResultStatus.unavailable) {
          message = '无法打开系统分享';
        }
      } else {
        final service = ref.read(chatAttachmentGallerySaveServiceProvider);
        message =
            (await service?.saveToGallery(photo))?.message ?? '当前设备不支持保存图片';
      }
    } catch (_) {
      message = share ? '无法分享此图片' : '图片保存失败';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(message), behavior: SnackBarBehavior.floating));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.thumbnail != null) {
      return GestureDetector(
        onLongPressStart: (event) => _open(event.globalPosition),
        onSecondaryTapUp: (event) => _open(event.globalPosition),
        child: widget.thumbnail,
      );
    }
    return IconButton(
      tooltip: '图片操作',
      color: widget.iconColor,
      onPressed: _busy ? null : () => _open(),
      icon: const Icon(Icons.more_horiz_rounded),
    );
  }
}

class _Gallery extends StatefulWidget {
  const _Gallery(this.photos, this.start, this.origin, this.generationDetails);
  final List<ChatAttachment> photos;
  final int start;
  final String origin;
  final Widget? generationDetails;
  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  late int _current = widget.start;
  late final _pages = PageController(initialPage: widget.start);
  bool _controls = true, _zoom = false, _dragging = false;
  double _drag = 0;
  int _pointers = 0;
  Offset? _down;
  void _finish({bool cancel = false}) {
    _down = null;
    if (!_dragging) return;
    if (!cancel && !_zoom && _drag > 90) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _dragging = false;
      _drag = 0;
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.photos;
    final motion = Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
    final time = context.motionDuration(motion.quick);
    return ScaffoldMessenger(
        child: Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(fit: StackFit.expand, children: [
              ColoredBox(
                  color: Colors.black
                      .withValues(alpha: 1 - (_drag / 420).clamp(0, .72))),
              AnimatedContainer(
                  duration: _dragging ? Duration.zero : time,
                  curve: motion.easeOut,
                  transform: Matrix4.translationValues(0, _drag, 0),
                  child: Listener(
                    // InteractiveViewer owns the scale recognizer. Observe one
                    // unzoomed downward pointer without stealing pan or pinch.
                    onPointerDown: (e) {
                      if (++_pointers == 1) {
                        _down = _zoom ? null : e.position;
                      } else {
                        _finish(cancel: true);
                      }
                    },
                    onPointerMove: (e) {
                      final start = _down;
                      if (start == null || _zoom) return;
                      final delta = e.position - start;
                      if (!_dragging &&
                          (delta.dx.abs() > 12 || delta.dy < -12)) {
                        _down = null;
                        return;
                      }
                      if (_dragging || delta.dy > 12) {
                        setState(() {
                          _dragging = true;
                          _drag = delta.dy.clamp(0, double.infinity);
                        });
                      }
                    },
                    onPointerUp: (_) {
                      _pointers--;
                      _finish();
                    },
                    onPointerCancel: (_) {
                      _pointers--;
                      _finish(cancel: true);
                    },
                    child: PageView.builder(
                      controller: _pages,
                      itemCount: photos.length,
                      physics:
                          _zoom ? const NeverScrollableScrollPhysics() : null,
                      onPageChanged: (index) => setState(() {
                        _current = index;
                        _zoom = false;
                      }),
                      itemBuilder: (_, i) => _ZoomPage(
                        key: ValueKey(photos[i].localId),
                        photo: photos[i],
                        active: i == _current,
                        origin: widget.origin,
                        onTap: () => setState(() => _controls = !_controls),
                        onZoom: (zoom) {
                          if (_current == i && _zoom != zoom) {
                            setState(() => _zoom = zoom);
                          }
                        },
                      ),
                    ),
                  )),
              IgnorePointer(
                  ignoring: !_controls || _dragging,
                  child: AnimatedOpacity(
                      duration: time,
                      opacity: _controls && !_dragging ? 1 : 0,
                      child: SafeArea(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: Material(
                            color: Colors.black54,
                            child: Row(children: [
                              IconButton(
                                  key: const ValueKey(
                                      'chat-attachment-preview-close'),
                                  tooltip: '关闭',
                                  color: Colors.white,
                                  onPressed: () => Navigator.pop(context),
                                  icon: const Icon(Icons.close_rounded)),
                              Expanded(
                                  child: Center(
                                      heightFactor: 1,
                                      child: photos.length > 1
                                          ? Text(
                                              '${_current + 1} / ${photos.length}',
                                              style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 15))
                                          : null)),
                              PhotoActions(
                                  photo: photos[_current],
                                  generationDetails: widget.generationDetails),
                            ]),
                          ),
                        ),
                      ))),
            ])));
  }
}

class _ZoomPage extends StatefulWidget {
  const _ZoomPage(
      {super.key,
      required this.photo,
      required this.active,
      required this.origin,
      required this.onTap,
      required this.onZoom});
  final ChatAttachment photo;
  final bool active;
  final String origin;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoom;
  @override
  State<_ZoomPage> createState() => _ZoomPageState();
}

class _ZoomPageState extends State<_ZoomPage>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _controller = AnimationController(vsync: this);
  Offset _tap = Offset.zero;
  Matrix4Tween? _tween;
  bool get _zoomed => _transform.value.getMaxScaleOnAxis() > 1.01;
  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      _transform.value =
          _tween!.transform(Curves.easeOutCubic.transform(_controller.value));
    });
    _transform.addListener(() => widget.onZoom(_zoomed));
  }

  @override
  void dispose() {
    _controller.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _toggle() {
    final motion = Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
    _tween = Matrix4Tween(
        begin: _transform.value,
        end: _zoomed
            ? Matrix4.identity()
            : (Matrix4.identity()
              ..translateByDouble(-2 * _tap.dx, -2 * _tap.dy, 0, 1)
              ..scaleByDouble(3, 3, 1, 1)));
    _controller.duration = context.motionDuration(motion.standard);
    _controller.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onDoubleTapDown: (details) => _tap = details.localPosition,
        onDoubleTap: _toggle,
        child: InteractiveViewer(
            transformationController: _transform,
            minScale: 1,
            maxScale: 6,
            panEnabled: _zoomed,
            onInteractionStart: (_) => _controller.stop(),
            child: Center(
                child: HeroMode(
                    enabled: widget.active,
                    child: Hero(
                        tag: '${widget.origin}-${widget.photo.localId}',
                        child: ChatAttachmentImageContent(
                            key:
                                const ValueKey('chat-attachment-preview-image'),
                            attachment: widget.photo,
                            fit: BoxFit.contain,
                            invalidPlaceholder: const InvalidImagePlaceholder(
                                key: ValueKey(
                                    'chat-attachment-preview-fallback'),
                                backgroundColor: Colors.transparent,
                                iconColor: Colors.white70,
                                labelColor: Colors.white70,
                                iconSize: 56)))))));
  }
}
