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
import 'shared/app_action_tile.dart';
import 'animations/action_mark.dart';

/// An explicit contextual action, returned only after the sheet closes.
enum ComposerAction { stop, steer, queue, settings }

/// Open one sheet for attachments and optional actions on the active reply.
/// Ordinary desktop attachments still go straight to the platform picker.
Future<({List<ChatAttachment> items, ComposerAction? action})>
    chooseComposerAction(
  BuildContext context,
  ChatAttachmentPickerService? picker, {
  bool allowStop = false,
  ComposerAction? alternate,
}) async {
  final native = !kIsWeb &&
      {TargetPlatform.android, TargetPlatform.iOS}
          .contains(defaultTargetPlatform) &&
      picker is CameraAttachmentPicker;
  if (!native && !allowStop && alternate == null && picker != null) {
    return (items: await picker.pickImages(), action: null);
  }
  final choice = await showAppBottomSheet<_Choice>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      bodyPadding: EdgeInsets.fromLTRB(
          context.appThemeSpec.core.spacing.lg,
          0,
          context.appThemeSpec.core.spacing.lg,
          context.appThemeSpec.core.spacing.lg),
      body: _PhotoSheet(
          native: native,
          canAttach: picker != null,
          allowStop: allowStop,
          alternate: alternate));
  if (!context.mounted ||
      choice == null ||
      choice.action != null ||
      picker == null) {
    return (items: <ChatAttachment>[], action: choice?.action);
  }
  final more = choice.method != null
      ? await MobileInput.read(choice.method!)
      : choice.additional
          ? (choice.camera && picker is CameraAttachmentPicker
              ? await picker.takePhoto()
              : await picker.pickImages())
          : <ChatAttachment>[];
  if (choice.assets.isEmpty) return (items: more, action: null);
  final files = <XFile>[];
  for (final asset in choice.assets) {
    final file = await asset.file;
    if (file == null) throw const FormatException('照片暂时无法读取，请从系统相册重新选择');
    files.add(XFile(file.path));
  }
  return (
    items: [
      ...await ImagePickerChatAttachmentPickerService.fromFiles(files),
      ...more
    ],
    action: null
  );
}

class _Choice {
  const _Choice(
      {this.action,
      this.method,
      this.camera = false,
      this.assets = const [],
      this.additional = false});
  final ComposerAction? action;
  final String? method;
  final bool camera;
  final bool additional;
  final List<AssetEntity> assets;
}

class _PhotoSheet extends StatefulWidget {
  const _PhotoSheet(
      {required this.native,
      required this.canAttach,
      required this.allowStop,
      required this.alternate});
  final bool native;
  final bool canAttach;
  final bool allowStop;
  final ComposerAction? alternate;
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
    if (widget.native) _load(false);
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
    Widget action(String label, IconData icon, _Choice choice) => AppActionTile(
          icon: icon,
          label: label,
          onPressed: () => finish(_Choice(
              method: choice.method,
              camera: choice.camera,
              assets: List.of(_picked),
              additional: true)),
        );
    final alternate = widget.alternate;
    return SingleChildScrollView(
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Row(children: [
            Expanded(
                child: Text(
                    widget.allowStop || alternate != null ? '更多操作' : '添加附件',
                    style: context.sectionTitle)),
            if (_picked.isNotEmpty)
              FilledButton(
                  onPressed: () => finish(_Choice(assets: List.of(_picked))),
                  child: Text('添加 (${_picked.length})'))
            else ...[
              IconButton(
                  tooltip: '设置',
                  onPressed: () =>
                      finish(const _Choice(action: ComposerAction.settings)),
                  icon: const Icon(Icons.tune_rounded, size: 19)),
              const AppSheetCloseButton(),
            ],
          ]),
          SizedBox(height: gap.xs),
          if ((widget.allowStop || alternate != null) && _picked.isEmpty) ...[
            AppActionGroup(children: [
              if (alternate != null)
                AppActionTile(
                    icon: alternate == ComposerAction.steer
                        ? Icons.vertical_align_top_rounded
                        : Icons.playlist_add_rounded,
                    label: alternate == ComposerAction.steer
                        ? '这次立即引导'
                        : '这次排到下一轮',
                    emphasized: true,
                    onPressed: () => finish(_Choice(action: alternate))),
              if (widget.allowStop)
                AppActionTile(
                    icon: Icons.stop_circle_outlined,
                    label: '停止回答，保留草稿',
                    onPressed: () =>
                        finish(const _Choice(action: ComposerAction.stop))),
            ]),
            if (widget.canAttach) SizedBox(height: gap.lg),
          ],
          if (widget.native) ...[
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
                                        child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              ColoredBox(
                                                  color: palette
                                                      .surfaceContainerHighest,
                                                  child: _RecentThumb(
                                                      key: ValueKey(photo.id),
                                                      photo: photo)),
                                              AnimatedContainer(
                                                  duration: context
                                                      .motionDuration(spec
                                                          .core.motion.quick),
                                                  decoration: BoxDecoration(
                                                      borderRadius: radius,
                                                      border: n > 0
                                                          ? Border.all(
                                                              color: palette
                                                                  .primary,
                                                              width: 3)
                                                          : null,
                                                      color: n > 0
                                                          ? palette.scrim
                                                              .withValues(
                                                                  alpha: .18)
                                                          : null)),
                                              Positioned(
                                                  top: gap.xs,
                                                  right: gap.xs,
                                                  child: Container(
                                                      width: 23,
                                                      height: 23,
                                                      alignment:
                                                          Alignment.center,
                                                      decoration: BoxDecoration(
                                                          shape:
                                                              BoxShape.circle,
                                                          color: n > 0
                                                              ? palette.primary
                                                              : palette.scrim
                                                                  .withValues(
                                                                      alpha:
                                                                          .2),
                                                          border: Border.all(
                                                              color: palette
                                                                  .onPrimary,
                                                              width: 1.5)),
                                                      child: n > 0
                                                          ? Text('$n',
                                                              style: context.uiType(
                                                                  12,
                                                                  color: palette
                                                                      .onPrimary,
                                                                  weight:
                                                                      FontWeight
                                                                          .w600))
                                                          : null)),
                                            ])))));
                      }))
            else if (_busy)
              Padding(
                padding: EdgeInsets.all(gap.md),
                child: const Center(
                    child: ActionMark(
                        glyph: ActionGlyph.process, running: true, size: 18)),
              )
            else if (photos == null && !_denied)
              Material(
                color: spec.structuredSurface.withValues(alpha: .6),
                borderRadius: radius,
                child: InkWell(
                  borderRadius: radius,
                  onTap: () => _load(true),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal: gap.md, vertical: gap.sm),
                    child: Row(children: [
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text('开启照片预览',
                                style: context.uiType(14,
                                    weight: FontWeight.w600)),
                            Text('在这里直接选取最近照片', style: context.captionStyle),
                          ])),
                      SizedBox(width: gap.sm),
                      Icon(Icons.chevron_right_rounded,
                          color: spec.secondaryText, size: 18),
                    ]),
                  ),
                ),
              ),
            if (_busy ||
                photos?.isNotEmpty == true ||
                (photos == null && !_denied))
              SizedBox(height: gap.sm),
            AppActionGroup(children: [
              action('拍照', Icons.photo_camera_outlined,
                  const _Choice(camera: true)),
              action('相册', Icons.photo_library_outlined, const _Choice()),
              action('文档', Icons.description_outlined,
                  const _Choice(method: 'pick')),
              action('粘贴', Icons.content_paste_rounded,
                  const _Choice(method: 'paste')),
            ]),
          ] else if (widget.canAttach)
            action('添加附件', Icons.attach_file_rounded, const _Choice()),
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
