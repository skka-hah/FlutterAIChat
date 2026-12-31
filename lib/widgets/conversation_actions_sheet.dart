import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../providers/chat_list_placement_provider.dart';
import '../providers/chat_providers.dart';
import '../providers/memory_providers.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'confirm_dialog.dart';
import 'shared/app_action_tile.dart';
import 'shared/app_bottom_sheet.dart';

enum _Action { pin, unpin, archive, restore, rename, pause, resume, delete }

/// All changes target the conversation that opened the menu, even if a
/// notification switches the visible chat while the sheet is open.
Future<void> showConversationActions(
  BuildContext context,
  WidgetRef ref,
  ChatGroup group,
) async {
  final id = group.id;
  if (id == null) return;
  final external = !group.isLocal;
  final action = await showAppBottomSheet<_Action>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: group.title,
    body: _ConversationActions(group),
  );
  if (!context.mounted || action == null) return;
  final messenger = ScaffoldMessenger.of(context);
  bool saved;
  switch (action) {
    case _Action.pin:
    case _Action.unpin:
    case _Action.archive:
    case _Action.restore:
      saved = await ref.read(chatListPlacementProvider.notifier).move(
            id,
            switch (action) {
              _Action.pin => ChatPlacement.pinned,
              _Action.archive => ChatPlacement.archived,
              _ => ChatPlacement.recent,
            },
          );
    case _Action.rename:
      final title = await showAppBottomSheet<String>(
        context: context,
        mode: AppBottomSheetMode.adaptive,
        title: external ? '修改本机对话名称' : '重命名对话',
        body: _RenameConversation(group.title),
      );
      if (!context.mounted || title == null) return;
      saved = await ref
          .read(chatGroupTitleControllerProvider)
          .renameGroup(id, title);
    case _Action.pause:
    case _Action.resume:
      saved = await ref
          .read(memoryPausedProvider(id).notifier)
          .setPaused(action == _Action.pause);
    case _Action.delete:
      final controller = ref.read(chatControllerProvider);
      if (ref.read(chatSendStateForGroupProvider(id)).phase !=
          ChatSendPhase.idle) {
        return;
      }
      final label = group.title.characters;
      final name = label.length > 48 ? '${label.take(48)}…' : group.title;
      var confirmed = false;
      await showDialog<void>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: external ? '从此设备移除对话' : '删除对话',
          content:
              external ? '将从此设备移除“$name”。远端会话记录将保留。' : '确定要删除“$name”吗？此操作不可恢复。',
          confirmText: external ? '移除' : '删除',
          onConfirm: () => confirmed = true,
        ),
      );
      if (!confirmed || !context.mounted) return;
      try {
        await controller.deleteGroup(id);
      } catch (_) {
        if (messenger.mounted) {
          messenger.showSnackBar(const SnackBar(content: Text('未能删除对话，请重试')));
        }
      }
      return;
  }
  if (!saved && messenger.mounted) {
    messenger.showSnackBar(const SnackBar(content: Text('未能保存更改，请重试')));
  }
}

class _ConversationActions extends ConsumerWidget {
  const _ConversationActions(this.group);
  final ChatGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = group.id!;
    final placement = ref.watch(chatListPlacementProvider.select((s) => s[id]));
    final external = !group.isLocal;
    final showMemory = !external && ref.watch(canPauseMemoryProvider);
    final paused = showMemory && ref.watch(memoryPausedProvider(id));
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final busy = ref.watch(chatSendStateForGroupProvider(id)
        .select((s) => s.phase != ChatSendPhase.idle));
    void select(_Action action) => Navigator.pop(context, action);
    final radius = BorderRadius.circular(colors.core.radius.lg);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppActionGroup(children: [
          if (placement == ChatPlacement.pinned)
            AppActionTile(
                icon: LucideIcons.pin,
                label: '取消置顶',
                emphasized: true,
                onPressed: () => select(_Action.unpin))
          else if (placement != ChatPlacement.archived)
            AppActionTile(
                icon: LucideIcons.pin,
                label: '置顶',
                onPressed: () => select(_Action.pin)),
          AppActionTile(
              icon: LucideIcons.pencil,
              label: external ? '在本机重命名' : '重命名',
              onPressed: () => select(_Action.rename)),
          if (placement == ChatPlacement.archived)
            AppActionTile(
                icon: LucideIcons.archiveRestore,
                label: '移回对话列表',
                onPressed: () => select(_Action.restore))
          else
            AppActionTile(
                icon: LucideIcons.archive,
                label: '归档',
                onPressed: () => select(_Action.archive)),
        ]),
        if (placement != ChatPlacement.archived) ...[
          SizedBox(height: gap.xs),
          Text('归档后仍可搜索和恢复。', style: context.captionStyle),
        ],
        if (showMemory) ...[
          SizedBox(height: gap.lg),
          Material(
            color: colors.structuredSurface.withValues(alpha: .65),
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              onTap: () => select(paused ? _Action.resume : _Action.pause),
              child: Padding(
                padding: EdgeInsets.all(gap.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(paused ? '恢复自动记忆' : '暂停自动记忆',
                        style: context.uiType(15, weight: FontWeight.w500)),
                    SizedBox(height: gap.xxs),
                    Text(
                        paused
                            ? '从下一次提问起沿用全局记忆设置。'
                            : '仅本对话停止自动读取和保存长期记忆，对话记录照常保留。',
                        style: context.captionStyle),
                  ],
                ),
              ),
            ),
          ),
        ],
        SizedBox(height: gap.lg),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: colors.semantic.state.error,
            backgroundColor:
                busy ? colors.structuredSurface : colors.toolExceptionSurface,
            shape: RoundedRectangleBorder(borderRadius: radius),
            minimumSize: const Size(0, 48),
          ),
          onPressed: busy ? null : () => select(_Action.delete),
          child: Text(external ? '从此设备移除对话' : '删除对话'),
        ),
        if (busy) ...[
          SizedBox(height: gap.xs),
          Text('请先结束本对话的任务', style: context.captionStyle),
        ],
      ]),
    );
  }
}

class _RenameConversation extends StatefulWidget {
  const _RenameConversation(this.title);
  final String title;

  @override
  State<_RenameConversation> createState() => _RenameConversationState();
}

class _RenameConversationState extends State<_RenameConversation> {
  late final _editor = TextEditingController(text: widget.title)
    ..selection =
        TextSelection(baseOffset: 0, extentOffset: widget.title.length);

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  void _save() {
    final text = _editor.text.trim();
    if (text.isNotEmpty && text != widget.title) Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.lg, gap.sm, gap.lg, gap.md),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          key: const ValueKey('conversation-rename'),
          controller: _editor,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          decoration: const InputDecoration(hintText: '对话名称'),
        ),
        SizedBox(height: gap.md),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          SizedBox(width: gap.sm),
          ValueListenableBuilder(
            valueListenable: _editor,
            builder: (_, value, __) => FilledButton(
              onPressed:
                  value.text.trim().isEmpty || value.text.trim() == widget.title
                      ? null
                      : _save,
              child: const Text('保存'),
            ),
          ),
        ]),
      ]),
    );
  }
}
