import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../models/artifact/artifact_turn_projection.dart';
import '../models/artifact/artifact_type.dart';
import '../models/chat/chat_attachment.dart';
import '../pages/application_page.dart';
import '../pages/artifact_detail_page.dart';
import '../providers/chat_dependency_providers.dart';
import '../providers/conversation_files_provider.dart';
import '../services/artifact/artifact_theme_token_mapper.dart';
import '../services/conversation_file_save.dart';
import '../services/conversation_files.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'animations/action_mark.dart';
import 'chat_attachment_image_content.dart';
import 'chat_attachment_image_preview_dialog.dart';
import 'chat_blocks/artifact_preview_surface.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_menu.dart';

/// Open the current conversation's outputs and uploads without changing chats.
Future<void> showConversationFiles(BuildContext context, int groupId) =>
    showAppBottomSheet<void>(
      context: context,
      title: '对话文件',
      mode: AppBottomSheetMode.adaptive,
      body: _FileList(groupId),
    );

class _FileList extends ConsumerWidget {
  const _FileList(this.groupId);
  final int groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final provider = conversationFilesProvider(groupId);
    final state = ref.watch(provider);
    Widget notice(String text, Widget icon) => Padding(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.xl, gap.lg, gap.xl * 2),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            icon,
            SizedBox(width: gap.sm),
            Flexible(
                child: Text(text,
                    style: context.uiType(14, color: spec.secondaryText))),
          ]),
        );
    return state.when(
      loading: () => notice(
          '正在整理文件', const ActionMark(glyph: ActionGlyph.folder, running: true)),
      error: (_, __) => notice(
          '暂时无法读取文件',
          TextButton(
              onPressed: () => ref.invalidate(provider),
              child: const Text('重试'))),
      data: (files) {
        if (files.isEmpty) {
          return notice('这段对话里还没有文件',
              Icon(Icons.folder_open_rounded, color: spec.secondaryText));
        }
        final photos = [
          for (final entry in files)
            if (entry.isImage) entry.attachment!
        ];
        return ListView.builder(
          shrinkWrap: true,
          padding: EdgeInsets.only(bottom: gap.md),
          itemCount: files.length,
          itemBuilder: (context, index) {
            final entry = files[index];
            return _FileRow(
              key: ValueKey((entry.messageId, entry.attachment?.localId)),
              file: entry,
              photos: photos,
              groupId: groupId,
            );
          },
        );
      },
    );
  }
}

enum _Action { open, save, share }

class _FileRow extends ConsumerStatefulWidget {
  const _FileRow(
      {super.key,
      required this.file,
      required this.groupId,
      required this.photos});
  final ConversationFile file;
  final int groupId;
  final List<ChatAttachment> photos;

  @override
  ConsumerState<_FileRow> createState() => _FileRowState();
}

class _FileRowState extends ConsumerState<_FileRow> {
  _Action? _working;
  String? _feedback;

  Future<void> _run(_Action action) async {
    if (_working != null) return;
    final file = widget.file;
    final application = file.application;
    if (action == _Action.open && application != null) {
      // The full-screen host verifies ownership and reads the latest source.
      await Navigator.of(context).pushReplacement<void, void>(MaterialPageRoute(
        builder: (_) => ApplicationPage(projection: application),
      ));
      return;
    }
    if (file.isImage) {
      await showChatAttachmentImagePreview(context, widget.photos,
          index: widget.photos.indexOf(file.attachment!),
          origin: 'conversation-files-${widget.groupId}');
      return;
    }
    setState(() {
      _feedback = null;
      _working = action;
    });
    String? feedback;
    try {
      final bytes = file.isExtract
          ? utf8.encode(file.attachment!.documentText)
          : await file.readBytes(ref.read(fileToolRootServiceProvider));
      if (!mounted) return;
      if (action == _Action.open) {
        final source = utf8.decode(bytes);
        final visual = file.visual;
        if (visual != null) {
          await Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => ArtifactDetailPage(
              projection: ArtifactTurnProjection(
                artifactId: visual.id,
                type: visual.type,
                title: p.posix.withoutExtension(file.name),
                source: source,
                sourcePath: file.agentPath!,
                turnId: '${widget.groupId}_${file.messageId}',
                providerCallId: visual.callId,
                sourceMessageId: file.messageId,
                createdAt: file.updatedAt,
                updatedAt: file.updatedAt,
              ),
            ),
          ));
        } else {
          final padding = context.appThemeSpec.core.spacing.lg;
          await showAppBottomSheet<void>(
            context: context,
            title: file.name,
            subtitle: file.isExtract
                ? file.attachment!.documentTruncated
                    ? '仅保留发送的文字节选'
                    : '仅保留发送的提取文字'
                : null,
            mode: AppBottomSheetMode.fixed80,
            bodyPadding: EdgeInsets.all(padding),
            body: SingleChildScrollView(child: SelectableText(source)),
          );
        }
        return;
      }
      final export = file.visual?.type == ArtifactType.html
          ? utf8.encode(buildFinalArtifactPreviewDocument(
              utf8.decode(bytes),
              lockScroll: false,
              reduceMotion: MediaQuery.disableAnimationsOf(context),
              hostCssVariables:
                  ArtifactThemeTokenMapper.fromSpec(context.appThemeSpec),
            ))
          : bytes;
      final name = file.name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
      final mime = lookupMimeType(name) ?? 'application/octet-stream';
      if (action == _Action.save) {
        if (await saveConversationFile(
            name: name, mimeType: mime, bytes: export)) {
          feedback = '已保存副本';
        }
      } else {
        final box = context.findRenderObject()! as RenderBox;
        final result = await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(export, name: name, mimeType: mime)],
          fileNameOverrides: [name],
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ));
        if (result.status == ShareResultStatus.unavailable) {
          feedback = '当前设备无法分享文件';
        }
      }
    } on FormatException {
      feedback = '无法预览此格式，可通过文件菜单导出';
    } catch (_) {
      feedback = switch (action) {
        _Action.open => '无法打开文件，文件可能已更改或移除',
        _Action.save => '保存失败，请重试',
        _Action.share => '分享失败，请重试',
      };
    } finally {
      if (mounted) {
        setState(() {
          _working = null;
          _feedback = feedback;
        });
      }
    }
  }

  String _subtitle(ConversationFile file) {
    final date = file.updatedAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final when =
        '${date.month}月${date.day}日 ${two(date.hour)}:${two(date.minute)}';
    final label = file.isExtract
        ? file.attachment!.documentTruncated
            ? '上传 · 文字节选'
            : '上传 · 提取文字'
        : file.uploaded
            ? '已上传'
            : file.application != null
                ? '应用'
                : 'AI 生成';
    return '$label  ·  $when';
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final file = widget.file;
    final working = _working;
    final radius = BorderRadius.circular(spec.core.radius.sm);
    final leading = file.isImage
        ? ClipRRect(
            borderRadius: radius,
            child: ChatAttachmentImageContent(
                attachment: file.attachment!,
                fit: BoxFit.cover,
                decodeWidth: 144),
          )
        : DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              color: spec.workflowRunning.withValues(alpha: .09),
            ),
            child: Icon(
                file.application != null
                    ? Icons.widgets_outlined
                    : switch (file.visual?.type) {
                        ArtifactType.html => Icons.web_outlined,
                        ArtifactType.svg => Icons.draw_outlined,
                        null => Icons.description_outlined,
                      },
                color: spec.workflowRunning,
                size: 22),
          );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: working == null ? () => _run(_Action.open) : null,
        child: Padding(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.md, gap.xs, gap.md),
          child: Row(children: [
            SizedBox.square(dimension: 42, child: leading),
            SizedBox(width: gap.md),
            Expanded(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(file.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiType(15,
                        color: spec.primaryText, weight: FontWeight.w500)),
                SizedBox(height: gap.xxs),
                Text(
                    switch (working) {
                      _Action.open => '正在打开文件',
                      _Action.save => '正在保存副本',
                      _Action.share => '正在准备分享',
                      null => _feedback ?? _subtitle(file),
                    },
                    style: context.uiType(12, color: spec.secondaryText)),
              ],
            )),
            if (working != null)
              SizedBox.square(
                  dimension: 48,
                  child: Center(
                      child: ActionMark(
                          glyph: working == _Action.open
                              ? ActionGlyph.read
                              : working == _Action.save
                                  ? ActionGlyph.write
                                  : ActionGlyph.share,
                          running: true)))
            else if (file.isImage)
              PhotoActions(
                  photo: file.attachment!, iconColor: spec.secondaryText)
            else if (file.isExtract)
              IconButton(
                tooltip: '查看文字',
                onPressed: () => _run(_Action.open),
                icon: Icon(Icons.chevron_right_rounded,
                    color: spec.secondaryText),
              )
            else if (!supportsConversationFileSave)
              IconButton(
                tooltip: '分享文件',
                onPressed: () => _run(_Action.share),
                icon: Icon(Icons.ios_share_rounded,
                    color: spec.secondaryText, size: 20),
              )
            else
              PopupMenuButton<_Action>(
                tooltip: '文件操作',
                popUpAnimationStyle: appMenuAnimation(context),
                icon: Icon(Icons.more_horiz_rounded, color: spec.secondaryText),
                onSelected: _run,
                itemBuilder: (context) => [
                  appMenuItem(context,
                      value: _Action.save,
                      icon: Icons.download_rounded,
                      label: '另存为'),
                  appMenuItem(context,
                      value: _Action.share,
                      icon: Icons.ios_share_rounded,
                      label: '分享'),
                ],
              ),
          ]),
        ),
      ),
    );
  }
}
