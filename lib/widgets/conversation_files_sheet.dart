import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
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
import 'chat_document_attachment.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_menu.dart';
import 'shared/app_press_feedback.dart';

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
    Widget notice(String text, Widget icon, {VoidCallback? retry}) =>
        SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.md, gap.lg, gap.xl),
          child: Semantics(
            liveRegion: true,
            child: Row(children: [
              _FileIcon(child: icon),
              SizedBox(width: gap.md),
              Expanded(
                  child: Text(text,
                      style: context.uiType(14, color: spec.secondaryText))),
              if (retry != null) ...[
                SizedBox(width: gap.sm),
                TextButton(onPressed: retry, child: const Text('重试')),
              ],
            ]),
          ),
        );
    return state.when(
      skipLoadingOnRefresh: false,
      skipLoadingOnReload: true,
      loading: () => notice(
          '正在整理文件', const ActionMark(glyph: ActionGlyph.folder, running: true)),
      error: (_, __) => notice(
          '暂时无法读取文件',
          Icon(CupertinoIcons.exclamationmark_triangle,
              size: 18, color: spec.workflowWarning),
          retry: () => ref.invalidate(provider)),
      data: (files) {
        if (files.isEmpty) {
          return notice(
              '这段对话里还没有文件',
              Icon(AppChatIcon.conversationFiles.icon,
                  size: AppChatIcon.conversationFiles.size,
                  color: spec.secondaryText));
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

class _FileIcon extends StatelessWidget {
  const _FileIcon({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(spec.core.radius.md),
        color: spec.structuredSurface,
      ),
      alignment: Alignment.center,
      child: child,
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
    if (file.isExtract) {
      await showDocumentExcerpt(context, file.attachment!,
          draft: false, title: file.name);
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
      final bytes = await file.readBytes(ref.read(fileToolRootServiceProvider));
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (action == _Action.open) {
        final source = utf8.decode(bytes);
        final visual = file.visual;
        // Reading is complete. Do not run a progress mark behind the preview.
        setState(() => _working = null);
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
          await showConversationTextPreview(context,
              title: file.name, text: source);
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
                ? file.application!.applicationState ==
                        ApplicationEntryState.replaced
                    ? '已被替代的应用'
                    : '应用'
                : 'AI 生成';
    return '$label  ·  $when';
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final file = widget.file;
    final working = _working;
    final leading = file.isImage
        ? ClipRRect(
            borderRadius: BorderRadius.circular(spec.core.radius.md),
            child: SizedBox.square(
              dimension: 42,
              child: ChatAttachmentImageContent(
                  attachment: file.attachment!,
                  fit: BoxFit.cover,
                  decodeWidth: 144),
            ),
          )
        : _FileIcon(
            child: Icon(
                file.application != null
                    ? CupertinoIcons.square_grid_2x2
                    : switch (file.visual?.type) {
                        ArtifactType.html => CupertinoIcons.globe,
                        ArtifactType.svg => CupertinoIcons.pencil_outline,
                        null => CupertinoIcons.doc_text,
                      },
                color:
                    file.uploaded ? spec.secondaryText : spec.workflowRunning,
                size: 20),
          );
    final subtitle = switch (working) {
      _Action.open => '正在打开文件',
      _Action.save => '正在保存副本',
      _Action.share => '正在准备分享',
      null => _feedback ?? _subtitle(file),
    };
    // Opening and exporting a file have separate hit and accessibility areas.
    return Material(
      color: Colors.transparent,
      child: Padding(
        padding: EdgeInsetsDirectional.only(end: gap.xs),
        child: Row(children: [
          Expanded(
              child: AppPressFeedback(
                  pressedScale: 1,
                  enabled: working == null,
                  child: InkWell(
                    highlightColor: Colors.transparent,
                    onTap: working == null ? () => _run(_Action.open) : null,
                    child: Padding(
                      padding: EdgeInsetsDirectional.fromSTEB(
                          gap.lg, gap.sm, gap.xs, gap.sm),
                      child: Row(children: [
                        leading,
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
                                    weight: FontWeight.w500)),
                            SizedBox(height: gap.xxs),
                            Semantics(
                              liveRegion: working != null || _feedback != null,
                              child: Text(subtitle,
                                  style: context.uiType(12,
                                      color: spec.secondaryText)),
                            ),
                          ],
                        )),
                        if (file.isExtract)
                          SizedBox.square(
                              dimension: 44,
                              child: Icon(CupertinoIcons.chevron_right,
                                  color: spec.secondaryText, size: 15)),
                      ]),
                    ),
                  ))),
          if (!file.isExtract)
            SizedBox.square(dimension: 44, child: _action(context, working)),
        ]),
      ),
    );
  }

  Widget _action(BuildContext context, _Action? working) {
    final color = context.appThemeSpec.secondaryText;
    if (working != null) {
      return Center(
          child: ActionMark(
        glyph: switch (working) {
          _Action.open => ActionGlyph.read,
          _Action.save => ActionGlyph.write,
          _Action.share => ActionGlyph.share,
        },
        running: true,
      ));
    }
    if (widget.file.isImage) {
      return PhotoActions(
        photo: widget.file.attachment!,
        iconColor: color,
        onFeedback: (message) => setState(() => _feedback = message),
      );
    }
    if (!supportsConversationFileSave) {
      return IconButton(
        tooltip: '分享文件',
        onPressed: () => _run(_Action.share),
        icon: Icon(CupertinoIcons.share, color: color, size: 18),
      );
    }
    return AppMenuButton<_Action>(
      tooltip: '文件操作',
      icon: Icon(AppChatIcon.more.icon,
          size: AppChatIcon.more.size, color: color),
      onSelected: _run,
      items: const [
        AppMenuItem(
            value: _Action.save,
            icon: CupertinoIcons.arrow_down_to_line,
            label: '另存为'),
        AppMenuItem(
            value: _Action.share, icon: CupertinoIcons.share, label: '分享'),
      ],
    );
  }
}
