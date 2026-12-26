import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_manager/photo_manager.dart';

import '../models/chat/chat_attachment.dart';
import '../services/attachments/chat_attachment_picker_service.dart';
import '../services/attachments/image_picker_chat_attachment_picker_service.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import '../services/attachments/mobile_input.dart';
import 'chat_attachment_image_content.dart';
import 'shared/app_bottom_sheet.dart';

/// Chooses photos without requesting library access for the system picker.
Future<List<ChatAttachment>> chooseChatPhotos(
    BuildContext context, ChatAttachmentPickerService picker) async {
  final native = !kIsWeb &&
      {TargetPlatform.android, TargetPlatform.iOS}
          .contains(defaultTargetPlatform);
  if (!native || picker is! CameraAttachmentPicker) return picker.pickImages();
  final choice = await showAppBottomSheet<_Choice>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      bodyPadding: EdgeInsets.all(context.appThemeSpec.core.spacing.lg),
      body: const _PhotoSheet());
  if (!context.mounted || choice == null) return [];
  final more = choice.method != null
      ? await MobileInput.read(choice.method!)
      : choice.additional
          ? (choice.camera
              ? await picker.takePhoto()
              : await picker.pickImages())
          : <ChatAttachment>[];
  if (choice.assets.isEmpty) return more;
  final files = <XFile>[];
  for (final asset in choice.assets) {
    final file = await asset.file;
    if (file == null) throw const FormatException('照片暂时无法读取，请从系统相册重新选择');
    files.add(XFile(file.path));
  }
  return [
    ...await ImagePickerChatAttachmentPickerService.fromFiles(files),
    ...more
  ];
}

class _Choice {
  const _Choice(
      {this.method,
      this.camera = false,
      this.assets = const [],
      this.additional = false});
  final String? method;
  final bool camera;
  final bool additional;
  final List<AssetEntity> assets;
}

class _PhotoSheet extends StatefulWidget {
  const _PhotoSheet();
  @override
  State<_PhotoSheet> createState() => _PhotoSheetState();
}

class _PhotoSheetState extends State<_PhotoSheet> {
  static const _option = PermissionRequestOption(
      androidPermission:
          AndroidPermission(type: RequestType.image, mediaLocation: false));
  List<AssetEntity>? _photos;
  final _picked = <AssetEntity>[];
  bool _busy = true;
  bool _denied = false;
  @override
  void initState() {
    super.initState();
    _load(false);
  }

  Future<void> _load(bool request) async {
    if (request) setState(() => _busy = true);
    try {
      final state = request
          ? await PhotoManager.requestPermissionExtend(requestOption: _option)
          : await PhotoManager.getPermissionState(requestOption: _option);
      if (!mounted) return;
      if (state.hasAccess) {
        _photos = await PhotoManager.getAssetListRange(
            start: 0, end: 24, type: RequestType.image);
      } else if (request) {
        _denied = true;
      }
    } on Exception {
      _denied = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.md);
    final photos = _photos;
    final palette = Theme.of(context).colorScheme;
    void finish(_Choice choice) => Navigator.pop(context, choice);
    Widget action(String label, IconData icon, _Choice choice) => ListTile(
          contentPadding: EdgeInsets.symmetric(horizontal: gap.xxs),
          shape: RoundedRectangleBorder(borderRadius: radius),
          leading: Icon(icon, color: spec.secondaryText, size: 22),
          title:
              Text(label, style: context.uiType(15, weight: FontWeight.w500)),
          onTap: () => finish(_Choice(
              method: choice.method,
              camera: choice.camera,
              assets: List.of(_picked),
              additional: true)),
        );
    return SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(child: Text('最近照片', style: context.sectionTitle)),
        if (_picked.isNotEmpty)
          FilledButton(
              onPressed: () => finish(_Choice(assets: List.of(_picked))),
              child: Text('添加 (${_picked.length})'))
        else
          IconButton(
              tooltip: '关闭',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded, size: 20)),
      ]),
      SizedBox(height: gap.xs),
      if (photos != null && photos.isNotEmpty)
        SizedBox(
            height: 110,
            child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: photos.length,
                separatorBuilder: (_, __) => SizedBox(width: gap.xs),
                itemBuilder: (_, i) {
                  final photo = photos[i];
                  final n = _picked.indexOf(photo) + 1;
                  return Semantics(
                      button: true,
                      selected: n > 0,
                      label: '照片 ${i + 1}',
                      child: GestureDetector(
                          onTap: () => setState(() {
                                if (n > 0) {
                                  _picked.remove(photo);
                                } else {
                                  _picked.add(photo);
                                }
                              }),
                          child: ClipRRect(
                              borderRadius: radius,
                              child: SizedBox.square(
                                  dimension: 110,
                                  child: Stack(fit: StackFit.expand, children: [
                                    ColoredBox(
                                        color: palette.surfaceContainerHighest,
                                        child: _RecentThumb(
                                            key: ValueKey(photo.id),
                                            photo: photo)),
                                    AnimatedContainer(
                                        duration: context.motionDuration(
                                            spec.core.motion.quick),
                                        decoration: BoxDecoration(
                                            borderRadius: radius,
                                            border: n > 0
                                                ? Border.all(
                                                    color: palette.primary,
                                                    width: 3)
                                                : null,
                                            color: n > 0
                                                ? palette.scrim
                                                    .withValues(alpha: .18)
                                                : null)),
                                    Positioned(
                                        top: gap.xs,
                                        right: gap.xs,
                                        child: Container(
                                            width: 23,
                                            height: 23,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: n > 0
                                                    ? palette.primary
                                                    : palette.scrim
                                                        .withValues(alpha: .2),
                                                border: Border.all(
                                                    color: palette.onPrimary,
                                                    width: 1.5)),
                                            child: n > 0
                                                ? Text('$n',
                                                    style: context.uiType(12,
                                                        color:
                                                            palette.onPrimary,
                                                        weight:
                                                            FontWeight.w600))
                                                : null)),
                                  ])))));
                }))
      else
        Container(
            constraints: const BoxConstraints(minHeight: 110),
            width: double.infinity,
            alignment: Alignment.center,
            padding: EdgeInsets.all(gap.lg),
            decoration: BoxDecoration(
                color: spec.userBubbleSurface, borderRadius: radius),
            child: _busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Column(children: [
                    Text(
                        photos != null
                            ? '没有可显示的照片'
                            : _denied
                                ? '仍可从系统相册选择照片'
                                : '允许访问后，可在这里直接选择最近照片',
                        style: context.captionStyle,
                        textAlign: TextAlign.center),
                    if (photos == null && !_denied)
                      TextButton(
                          onPressed: () => _load(true),
                          child: const Text('开启照片预览')),
                  ])),
      SizedBox(height: gap.sm),
      ...[
        action('拍照', Icons.photo_camera_outlined, const _Choice(camera: true)),
        action('从相册选择', Icons.photo_library_outlined, const _Choice()),
        action(
            '选择文档', Icons.description_outlined, const _Choice(method: 'pick')),
        action('从剪贴板添加', Icons.content_paste_rounded,
            const _Choice(method: 'paste')),
      ],
    ]));
  }
}

class _RecentThumb extends StatefulWidget {
  const _RecentThumb({super.key, required this.photo});
  final AssetEntity photo;
  @override
  State<_RecentThumb> createState() => _RecentThumbState();
}

class _RecentThumbState extends State<_RecentThumb> {
  late final _image =
      widget.photo.thumbnailDataWithSize(const ThumbnailSize.square(320));
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
      future: _image,
      builder: (_, result) {
        if (result.hasData) {
          return Image.memory(
            result.data!,
            fit: BoxFit.cover,
            frameBuilder: (_, image, frame, __) =>
                frame == null ? const ImageLoadingMark() : image,
            errorBuilder: (_, __, ___) =>
                const Icon(Icons.broken_image_outlined),
          );
        }
        return result.connectionState == ConnectionState.done
            ? const Icon(Icons.broken_image_outlined)
            : const ImageLoadingMark();
      });
}
