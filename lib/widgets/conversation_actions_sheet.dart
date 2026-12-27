import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../providers/chat_list_placement_provider.dart';
import '../providers/chat_providers.dart';
import '../providers/memory_providers.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'confirm_dialog.dart';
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
  final external = group.backendId != localAgentBackendId;
  final action = await showAppBottomSheet<_Action>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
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
      await showDialog<void>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: external ? '从此设备移除对话' : '删除对话',
          content:
              external ? '将从此设备移除“$name”。远端会话记录将保留。' : '确定要删除“$name”吗？此操作不可恢复。',
          confirmText: external ? '移除' : '删除',
          onConfirm: () => controller.deleteGroup(id),
        ),
      );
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
    final external = group.backendId != localAgentBackendId;
    final showMemory = !external && ref.watch(canPauseMemoryProvider);
    final paused = showMemory && ref.watch(memoryPausedProvider(id));
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final busy = ref.watch(chatSendStateForGroupProvider(id)
        .select((s) => s.phase != ChatSendPhase.idle));
    Widget row(_Action action, IconData icon, String name,
        {String? detail, bool enabled = true}) {
      final destructive = action == _Action.delete && enabled;
      final color =
          destructive ? colors.semantic.state.error : colors.primaryText;
      return ListTile(
        enabled: enabled,
        minLeadingWidth: 22,
        horizontalTitleGap: gap.md,
        contentPadding: EdgeInsets.symmetric(horizontal: gap.lg),
        leading:
            Icon(icon, size: 20, color: enabled ? color : colors.secondaryText),
        title: Text(name,
            style: context.uiType(16,
                color: enabled ? color : colors.secondaryText)),
        subtitle:
            detail == null ? null : Text(detail, style: context.captionStyle),
        onTap: enabled ? () => Navigator.pop(context, action) : null,
      );
    }

    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.sm),
          child: Text(group.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(14,
                  weight: FontWeight.w500, color: colors.secondaryText)),
        ),
        if (placement == ChatPlacement.pinned)
          row(_Action.unpin, Icons.push_pin_outlined, '取消置顶')
        else if (placement != ChatPlacement.archived)
          row(_Action.pin, Icons.push_pin_outlined, '置顶'),
        row(_Action.rename, Icons.edit_outlined, external ? '在本机重命名' : '重命名'),
        if (placement == ChatPlacement.archived)
          row(_Action.restore, Icons.unarchive_outlined, '移回对话列表')
        else
          row(_Action.archive, Icons.archive_outlined, '归档',
              detail: '从列表收起，仍可搜索和恢复'),
        if (showMemory)
          row(paused ? _Action.resume : _Action.pause,
              Icons.psychology_outlined, paused ? '恢复自动记忆' : '暂停自动记忆',
              detail:
                  paused ? '从下一次提问起沿用全局记忆设置' : '仅本对话停止自动读取和保存长期记忆，对话记录照常保留'),
        Divider(indent: gap.lg, endIndent: gap.lg, height: gap.sm),
        row(_Action.delete, Icons.delete_outline_rounded,
            external ? '从此设备移除对话' : '删除对话',
            enabled: !busy, detail: busy ? '请先结束本对话的任务' : null),
        SizedBox(height: gap.sm),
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
