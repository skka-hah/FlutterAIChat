import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../models/chat/chat_attachment.dart';
import '../providers/chat_dependency_providers.dart';
import '../services/attachments/chat_attachment_image_source.dart';
import '../theme/app_motion.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'animations/action_mark.dart';
import 'chat_attachment_image_content.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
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
  final snapshot = List<ChatAttachment>.unmodifiable(photos);
  return Navigator.of(context).push<void>(PageRouteBuilder<void>(
    opaque: false,
    transitionDuration: context.motionDuration(motion.standard),
    reverseTransitionDuration: context.motionDuration(motion.quick),
    pageBuilder: (_, __, ___) =>
        _Gallery(snapshot, index, origin, generationDetails),
    transitionsBuilder: (_, animation, __, child) =>
        FadeTransition(opacity: animation, child: child),
  ));
}

enum _PhotoAction { save, share, details }

/// Offers the same actions on a result thumbnail and in the full-screen viewer.
class PhotoActions extends ConsumerStatefulWidget {
  const PhotoActions(
      {super.key,
      required this.photo,
      this.thumbnail,
      this.generationDetails,
      this.onFeedback,
      this.iconColor = Colors.white});
  final ChatAttachment photo;

  /// Contrast against the gallery overlay or the conversation file list.
  final Color iconColor;

  /// Long-press target. Without a thumbnail, render a compact overflow button.
  final Widget? thumbnail;

  /// Optional metadata for images produced by the same tool call.
  final Widget? generationDetails;

  /// A sheet can show the result in the row instead of behind its modal barrier.
  final ValueChanged<String>? onFeedback;
  @override
  ConsumerState<PhotoActions> createState() => _PhotoActionsState();
}

class _PhotoActionsState extends ConsumerState<PhotoActions> {
  _PhotoAction? _working;
  Future<void> _open([Offset? position]) async {
    if (_working != null) return;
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
            icon: CupertinoIcons.arrow_down_to_line,
            label: '保存到相册'),
        appMenuItem(context,
            value: _PhotoAction.share, icon: CupertinoIcons.share, label: '分享'),
        if (details != null)
          appMenuItem(context,
              value: _PhotoAction.details,
              icon: CupertinoIcons.slider_horizontal_3,
              label: '生成详情'),
      ],
    );
    if (!mounted ||
        action == null ||
        _working != null ||
        photo.localId != widget.photo.localId) {
      return;
    }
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
    setState(() => _working = action);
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
      if (mounted) setState(() => _working = null);
    }
    if (message != null && mounted && widget.onFeedback != null) {
      widget.onFeedback!(message);
      return;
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
    final thumbnail = widget.thumbnail;
    final working = _working;
    if (working != null) {
      final share = working == _PhotoAction.share;
      final progress = Semantics(
        container: true,
        liveRegion: true,
        label: share ? '正在准备分享' : '正在保存图片',
        child: Center(
            child: ActionMark(
          glyph: share ? ActionGlyph.share : ActionGlyph.write,
          running: true,
          color: widget.iconColor,
        )),
      );
      if (thumbnail == null) {
        return SizedBox.square(dimension: 44, child: progress);
      }
      return Stack(alignment: Alignment.center, children: [
        thumbnail,
        IgnorePointer(
            child: DecoratedBox(
          decoration: const BoxDecoration(
              shape: BoxShape.circle, color: Colors.black54),
          child: SizedBox.square(dimension: 36, child: progress),
        )),
      ]);
    }
    if (thumbnail != null) {
      return GestureDetector(
        onLongPressStart: (event) => _open(event.globalPosition),
        onSecondaryTapUp: (event) => _open(event.globalPosition),
        child: thumbnail,
      );
    }
    return SizedBox.square(
        dimension: 44,
        child: IconButton(
          tooltip: '图片操作',
          color: widget.iconColor,
          onPressed: () => _open(),
          icon: Icon(AppChatIcon.more.icon, size: AppChatIcon.more.size),
        ));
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

  void _pageBy(int delta) {
    final next = _current + delta;
    if (_zoom ||
        _dragging ||
        next < 0 ||
        next >= widget.photos.length ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final motion = context.appThemeSpec.core.motion;
    final duration = context.motionDuration(motion.quick);
    if (duration == Duration.zero) {
      _pages.jumpToPage(next);
    } else {
      _pages.animateToPage(next, duration: duration, curve: motion.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.photos;
    final motion = Theme.of(context).extension<AppMotion>() ?? AppMotion.base();
    final time = context.motionDuration(motion.quick);
    final visible = _controls && !_dragging;
    final gallery = ScaffoldMessenger(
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
              ExcludeFocus(
                excluding: !visible,
                child: IgnorePointer(
                  ignoring: !visible,
                  child: AnimatedOpacity(
                    duration: time,
                    opacity: visible ? 1 : 0,
                    child: SafeArea(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: _toolbar(context, photos),
                      ),
                    ),
                  ),
                ),
              ),
            ])));
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
            () {
          if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _pageBy(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _pageBy(1),
      },
      child: Focus(autofocus: true, child: gallery),
    );
  }

  Widget _toolbar(BuildContext context, List<ChatAttachment> photos) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    // Each control keeps its own contrast over a light or dark photo.
    Widget control(Widget child) => Material(
          shape: const CircleBorder(),
          color: Colors.black54,
          child: SizedBox.square(dimension: 44, child: child),
        );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          control(IconButton(
            key: const ValueKey('chat-attachment-preview-close'),
            tooltip: '关闭',
            color: Colors.white,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(CupertinoIcons.xmark, size: 18),
          )),
          if (photos.length > 1)
            Flexible(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(spec.core.radius.pill),
                  color: Colors.black54,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: gap.md, vertical: gap.xxs),
                  child: Text('${_current + 1} / ${photos.length}',
                      semanticsLabel:
                          '第 ${_current + 1} 张，共 ${photos.length} 张',
                      style: context.uiType(14,
                          color: Colors.white, weight: FontWeight.w500)),
                ),
              ),
            ),
          control(PhotoActions(
              key: ValueKey(photos[_current].localId),
              photo: photos[_current],
              generationDetails: widget.generationDetails)),
        ],
      ),
    );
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
  late Animatable<Matrix4> _tween;
  bool get _zoomed => _transform.value.getMaxScaleOnAxis() > 1.01;
  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      _transform.value = _tween.evaluate(_controller);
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
                  ..scaleByDouble(3, 3, 1, 1)))
        .chain(CurveTween(curve: motion.easeOut));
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
