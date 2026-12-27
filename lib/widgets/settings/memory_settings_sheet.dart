import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_dependency_providers.dart';
import '../../providers/memory_providers.dart';
import '../../services/memory/memory_store.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_compact_switch.dart';
import '../shared/app_fields.dart';
import 'settings_row.dart';

/// Entry for managing saved topics and independent side-model permissions.
class MemorySettingsRow extends ConsumerWidget {
  const MemorySettingsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(memoryAccessProvider);
    return SettingsRow(
      title: '长期记忆',
      leading: const Icon(Icons.bookmarks_outlined),
      trailing: Text(
        switch (access) {
          (recall: true, save: true) => '使用并整理',
          (recall: true, save: false) => '仅使用',
          (recall: false, save: true) => '仅整理',
          _ => '手动管理',
        },
        style: context.uiType(13, color: context.appThemeSpec.secondaryText),
      ),
      onTap: () => showAppBottomSheet<void>(
        context: context,
        title: '长期记忆',
        subtitle: '默认手动管理。开启下方功能后，本轮用户文字与记忆索引会交给对话的辅助模型处理，可能产生额外费用。',
        mode: AppBottomSheetMode.adaptive,
        body: const _MemorySheet(),
      ),
    );
  }
}

class _MemorySheet extends ConsumerStatefulWidget {
  const _MemorySheet();

  @override
  ConsumerState<_MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends ConsumerState<_MemorySheet> {
  late final _store = ref.read(memoryStoreProvider)!;
  late Future<List<MemoryTopic>> _topics = _store.list();

  Future<void> _edit(MemoryTopic topic) async {
    final changed = await showAppBottomSheet<bool>(
      context: context,
      title: '编辑记忆',
      mode: AppBottomSheetMode.adaptive,
      body: _Editor(store: _store, topic: topic),
    );
    if (mounted && changed == true) setState(() => _topics = _store.list());
  }

  Future<void> _access({bool? recall, bool? save}) async {
    await ref
        .read(appSettingsRepositoryProvider)
        .saveMemoryAccess(recall: recall, save: save);
    if (mounted) ref.invalidate(memoryAccessProvider);
  }

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(memoryAccessProvider);
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final muted = context.uiType(13, color: spec.secondaryText);
    return ListView(
      shrinkWrap: true,
      padding: EdgeInsets.only(bottom: spacing.lg),
      children: [
        SettingsRow.toggle(
          title: '跨对话使用',
          trailing: AppCompactSwitch(
              value: access.recall, onChanged: (v) => _access(recall: v)),
        ),
        SettingsRow.toggle(
          title: '自动整理',
          trailing: AppCompactSwitch(
              value: access.save, onChanged: (v) => _access(save: v)),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
              spacing.lg, spacing.xs, spacing.lg, spacing.lg),
          child: Text('跨对话使用会把相关记忆提供给对话模型。自动整理会在对话结束后保存或更新长期偏好。关闭开关会保留已存内容。',
              style: muted),
        ),
        Padding(
          padding: EdgeInsets.all(spacing.lg),
          child:
              Text('已保存', style: context.uiType(15, weight: FontWeight.w600)),
        ),
        FutureBuilder<List<MemoryTopic>>(
          future: _topics,
          builder: (context, snapshot) {
            final topics = snapshot.data;
            if (topics == null && !snapshot.hasError) {
              return Padding(
                padding: EdgeInsets.all(spacing.lg),
                child: Row(children: [
                  const ActionMark(glyph: ActionGlyph.read, running: true),
                  SizedBox(width: spacing.xs),
                  Text('正在读取…', style: muted),
                ]),
              );
            }
            if (topics == null || topics.isEmpty) {
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: spacing.lg),
                child: Text(
                  snapshot.hasError
                      ? '暂时无法读取记忆。'
                      : '还没有记忆。你也可以在聊天中直接告诉我需要记住什么。',
                  style: muted,
                ),
              );
            }
            return Column(children: [
              for (final topic in topics)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                      spacing.lg, 0, spacing.lg, spacing.xs),
                  child: Material(
                    color: spec.structuredSurface.withValues(alpha: .7),
                    borderRadius: BorderRadius.circular(spec.core.radius.lg),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(spec.core.radius.lg),
                      onTap: () => _edit(topic),
                      child: Padding(
                        padding: EdgeInsets.all(spacing.lg),
                        child: Row(children: [
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(topic.name,
                                      style: context.uiType(14,
                                          weight: FontWeight.w500)),
                                  SizedBox(height: spacing.xs),
                                  Text(topic.text,
                                      style: muted,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                ]),
                          ),
                          SizedBox(width: spacing.md),
                          Icon(Icons.chevron_right_rounded,
                              color: spec.secondaryText, size: 18),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]);
          },
        ),
      ],
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor({required this.store, required this.topic});
  final MemoryStore store;
  final MemoryTopic topic;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _title = TextEditingController(text: widget.topic.name);
  late final _description =
      TextEditingController(text: widget.topic.description);
  late final _text = TextEditingController(text: widget.topic.text);
  bool _confirmDelete = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit({bool delete = false}) async {
    setState(() => _busy = true);
    try {
      if (delete) {
        await widget.store.delete(widget.topic);
      } else {
        await widget.store.save(
          original: widget.topic,
          name: _title.text.trim(),
          description: _description.text.trim(),
          type: widget.topic.type,
          text: _text.text.trim(),
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is FormatException
            ? '请填写简短的标题、索引提示和正文。'
            : '修改未保存。请重新打开长期记忆后重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    return SingleChildScrollView(
      padding: EdgeInsets.all(spacing.lg),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppTextInputField(label: '标题', hintText: '主题', controller: _title),
        SizedBox(height: spacing.md),
        AppTextInputField(
            label: '索引提示', hintText: '什么时候使用这条记忆', controller: _description),
        SizedBox(height: spacing.md),
        TextField(
          controller: _text,
          style: context.uiType(14),
          minLines: 3,
          maxLines: 8,
          maxLength: 2000,
          decoration: const InputDecoration(labelText: '记忆内容'),
        ),
        if (_error != null)
          Text(_error!,
              style: context.uiType(13,
                  color: Theme.of(context).colorScheme.error)),
        SizedBox(height: spacing.md),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          TextButton(
            onPressed: _busy
                ? null
                : () => _confirmDelete
                    ? _submit(delete: true)
                    : setState(() => _confirmDelete = true),
            style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error),
            child: Text(_confirmDelete ? '确认删除' : '删除记忆'),
          ),
          FilledButton(
            onPressed: _busy
                ? null
                : () => _confirmDelete
                    ? setState(() => _confirmDelete = false)
                    : _submit(),
            child: Text(_confirmDelete ? '取消' : '保存'),
          ),
        ]),
      ]),
    );
  }
}
