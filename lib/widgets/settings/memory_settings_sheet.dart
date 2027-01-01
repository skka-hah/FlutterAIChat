import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../providers/chat_dependency_providers.dart';
import '../../providers/memory_providers.dart';
import '../../services/memory/memory_store.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../confirm_dialog.dart';
import '../shared/app_alert.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_collapsible.dart';
import '../shared/app_compact_switch.dart';
import '../shared/app_fields.dart';
import '../shared/app_icon.dart';
import '../shared/app_press_feedback.dart';
import '../shared/app_settings_row.dart';
import '../shared/app_status_indicator.dart';

/// Opens the long-term memory management bottom sheet.
Future<void> showMemorySettingsSheet(BuildContext context) =>
    showAppBottomSheet<void>(
      context: context,
      title: '长期记忆',
      mode: AppBottomSheetMode.adaptive,
      body: const _MemorySheet(),
    );

/// Entry for managing saved topics and independent side-model permissions.
class MemorySettingsRow extends ConsumerWidget {
  const MemorySettingsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(memoryAccessProvider);
    return AppSettingsRow(
      title: '长期记忆',
      value: switch (access) {
        (recall: true, save: true) => '使用并整理',
        (recall: true, save: false) => '仅使用',
        (recall: false, save: true) => '仅整理',
        _ => '手动管理',
      },
      onTap: () => showMemorySettingsSheet(context),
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
    if (mounted && changed == true) _reload();
  }

  void _reload() {
    setState(() {
      _topics = _store.list();
    });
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
      padding:
          EdgeInsets.fromLTRB(spacing.lg, spacing.xxs, spacing.lg, spacing.lg),
      children: [
        Material(
          color: spec.structuredSurface.withValues(alpha: .68),
          borderRadius: BorderRadius.circular(spec.core.radius.lg),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: spacing.lg, vertical: spacing.xs),
            child: Column(children: [
              AppSettingsRow.toggle(
                title: '跨对话使用',
                trailing: AppCompactSwitch(
                    value: access.recall, onChanged: (v) => _access(recall: v)),
              ),
              AppSettingsRow.toggle(
                title: '自动整理',
                trailing: AppCompactSwitch(
                    value: access.save, onChanged: (v) => _access(save: v)),
              ),
            ]),
          ),
        ),
        const _MemoryDisclosure(),
        SizedBox(height: spacing.sm),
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
                  Flexible(child: Text('正在读取…', style: muted)),
                ]),
              );
            }
            if (snapshot.hasError) {
              return Row(children: [
                Expanded(child: Text('暂时无法读取记忆。', style: muted)),
                TextButton(
                  onPressed: _reload,
                  child: const Text('重试'),
                ),
              ]);
            }
            if (topics == null || topics.isEmpty) {
              return Padding(
                padding: EdgeInsets.symmetric(vertical: spacing.sm),
                child: Center(child: Text('还没有保存的记忆', style: muted)),
              );
            }
            return Column(children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                    spacing.xxs, spacing.xxs, spacing.xxs, spacing.xs),
                child: Row(children: [
                  Expanded(
                      child: Text('已保存',
                          style: context.uiType(15, weight: FontWeight.w600))),
                  Text('${topics.length} 条', style: muted),
                ]),
              ),
              for (final topic in topics)
                _MemoryEntry(topic: topic, onTap: () => _edit(topic)),
            ]);
          },
        ),
      ],
    );
  }
}

class _MemoryDisclosure extends StatefulWidget {
  const _MemoryDisclosure();

  @override
  State<_MemoryDisclosure> createState() => _MemoryDisclosureState();
}

class _MemoryDisclosureState extends State<_MemoryDisclosure> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final muted = context.uiType(13, color: spec.secondaryText);
    return Material(
      type: MaterialType.transparency,
      child: AppCollapsible(
        compact: true,
        expanded: _expanded,
        onChanged: (value) => setState(() => _expanded = value),
        hint: _expanded ? '收起使用说明' : '展开使用说明',
        header: Text('启用后辅助模型处理文字和记忆索引，可能收费。', style: muted),
        child: Padding(
          padding: EdgeInsets.fromLTRB(gap.xxs, 0, gap.xxs, gap.xs),
          child: Text(
            '仅处理你本轮输入的文字和记忆索引，不包括附件和工具输出。跨对话使用会让对话模型参考相关记忆。自动整理会在每轮结束后更新长期偏好。关闭开关会保留已存内容。',
            style: muted,
          ),
        ),
      ),
    );
  }
}

class _MemoryEntry extends StatelessWidget {
  const _MemoryEntry({required this.topic, required this.onTap});
  final MemoryTopic topic;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    return Padding(
      padding: EdgeInsets.only(bottom: gap.xxs),
      child: Material(
        color: spec.structuredSurface.withValues(alpha: .55),
        borderRadius: radius,
        child: AppPressFeedback(
            pressedScale: 1,
            shape: RoundedRectangleBorder(borderRadius: radius),
            child: InkWell(
              highlightColor: Colors.transparent,
              onTap: onTap,
              borderRadius: radius,
              child: Padding(
                padding:
                    EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.md),
                child: Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(topic.name,
                            style: context.uiType(14, weight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        SizedBox(height: gap.xxs),
                        Text(topic.text,
                            style:
                                context.uiType(13, color: spec.secondaryText),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ],
                    ),
                  ),
                  SizedBox(width: gap.md),
                  AppIcon(LucideIcons.chevronRight,
                      color: spec.secondaryText, size: AppIconSize.md),
                ]),
              ),
            )),
      ),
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
  bool _deleting = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _confirmDeletion() async {
    if (_busy || ModalRoute.isCurrentOf(context) != true) return;
    final topic = widget.topic;
    final motion = context.appThemeSpec.core.motion;
    var confirmed = false;
    await showDialog<void>(
      context: context,
      animationStyle: AnimationStyle(
        duration: context.motionDuration(motion.standard),
        reverseDuration: context.motionDuration(motion.quick),
      ),
      builder: (_) => ConfirmDialog(
        title: '删除记忆',
        content: '将永久删除「${topic.name}」及其索引。未保存的修改也会丢失。',
        confirmText: '确认删除',
        onConfirm: () => confirmed = true,
      ),
    );
    if (confirmed && mounted && identical(widget.topic, topic)) {
      await _submit(delete: true);
    }
  }

  Future<void> _submit({bool delete = false}) async {
    if (_busy || ModalRoute.isCurrentOf(context) != true) return;
    setState(() {
      _busy = true;
      _deleting = delete;
      _error = null;
    });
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
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = delete
            ? '未能删除记忆，请核对后重试。'
            : error is FormatException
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
        AppTextInputField(
            enabled: !_busy, label: '标题', hintText: '主题', controller: _title),
        SizedBox(height: spacing.md),
        AppTextInputField(
            enabled: !_busy,
            label: '索引提示',
            hintText: '什么时候使用这条记忆',
            controller: _description),
        SizedBox(height: spacing.md),
        AppTextArea(
          controller: _text,
          label: '记忆内容',
          maxLength: 2000,
          readOnly: _busy,
        ),
        if (_error case final message?) AppAlert(message: message),
        SizedBox(height: spacing.md),
        if (_busy)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: AppStatusIndicator(
              phase: AppStatusPhase.running,
              glyph: _deleting ? ActionGlyph.delete : ActionGlyph.write,
              label: _deleting ? '正在删除…' : '正在保存…',
            ),
          )
        else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: spacing.sm,
            children: [
              TextButton(
                onPressed: _confirmDeletion,
                style: TextButton.styleFrom(
                    foregroundColor: spec.semantic.state.error),
                child: const Text('删除记忆'),
              ),
              FilledButton(onPressed: _submit, child: const Text('保存')),
            ],
          ),
      ]),
    );
  }
}
