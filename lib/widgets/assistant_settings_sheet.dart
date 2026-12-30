import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/assistant_task_providers.dart';
import '../services/assistant_profile_store.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'assistant_avatar.dart';
import 'assistant_tasks_panel.dart';
import 'chat_top_model_picker.dart';
import 'settings/settings_activity.dart';
import 'shared/app_async_button.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_fields.dart';

/// Edits the local personality file and returns a task ID if one was selected.
Future<int?> showAssistantSettingsSheet(
  BuildContext context, {
  required AssistantProfileStore store,
  required bool Function() canWrite,
}) =>
    showAppBottomSheet<int>(
      context: context,
      mode: AppBottomSheetMode.fixed80,
      title: '设置',
      body: _AssistantSettingsSheet(store: store, canWrite: canWrite),
    );

enum _ProfileStatus { loading, ready, saving, conflict, readFailed, saveFailed }

class _AssistantSettingsSheet extends ConsumerStatefulWidget {
  const _AssistantSettingsSheet({required this.store, required this.canWrite});

  final AssistantProfileStore store;
  final bool Function() canWrite;

  @override
  ConsumerState<_AssistantSettingsSheet> createState() =>
      _AssistantSettingsSheetState();
}

class _AssistantSettingsSheetState
    extends ConsumerState<_AssistantSettingsSheet> {
  final _editor = TextEditingController();
  AssistantProfile? _profile;
  _ProfileStatus _status = _ProfileStatus.loading;
  bool _choosingTask = false;

  bool get _busy =>
      _status == _ProfileStatus.loading || _status == _ProfileStatus.saving;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final profile = await widget.store.read();
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _editor.text = profile.text;
        _status = _ProfileStatus.ready;
      });
    } catch (_) {
      if (mounted) setState(() => _status = _ProfileStatus.readFailed);
    }
  }

  void _reload() {
    if (_busy) return;
    setState(() => _status = _ProfileStatus.loading);
    unawaited(_read());
  }

  Future<void> _save() async {
    final profile = _profile;
    if (_busy || profile == null || _status == _ProfileStatus.conflict) return;
    setState(() => _status = _ProfileStatus.saving);
    try {
      final saved = await widget.store.save(
        _editor.text,
        expectedRevision: profile.revision,
        canWrite: () => mounted && widget.canWrite(),
      );
      if (!mounted) return;
      if (ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      } else {
        setState(() {
          _profile = saved;
          _status = _ProfileStatus.ready;
        });
      }
    } on AssistantProfileConflict {
      if (mounted) setState(() => _status = _ProfileStatus.conflict);
    } catch (_) {
      if (mounted) setState(() => _status = _ProfileStatus.saveFailed);
    }
  }

  Future<void> _chooseTask() async {
    if (_choosingTask || _status == _ProfileStatus.saving) return;
    _choosingTask = true;
    try {
      final id = await showAssistantTasksPanel(context);
      if (mounted && id != null && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context, id);
      }
    } finally {
      _choosingTask = false;
    }
  }

  void _editName(String name) {
    if (ModalRoute.isCurrentOf(context) != true) return;
    showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '改名字',
      body: _AssistantNameEditor(name: name, canWrite: widget.canWrite),
    );
  }

  Widget _feedback() => switch (_status) {
        _ProfileStatus.loading => const SettingsActivity(label: '正在读取性格'),
        _ProfileStatus.saving => const SettingsActivity(label: '正在保存'),
        _ProfileStatus.conflict => _reloadMessage('设定已在别处更新，当前草稿已保留。'),
        _ProfileStatus.readFailed => _reloadMessage('暂时无法读取性格。'),
        _ProfileStatus.saveFailed => Semantics(
            liveRegion: true,
            child: const Text('暂时无法保存，请重试。'),
          ),
        _ProfileStatus.ready => const SizedBox.shrink(),
      };

  Widget _reloadMessage(String message) => Wrap(
        alignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: context.appThemeSpec.core.spacing.xs,
        children: [
          Semantics(liveRegion: true, child: Text(message)),
          TextButton(
            onPressed: _reload,
            child: Text(_profile == null ? '重试' : '载入最新'),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final saving = _status == _ProfileStatus.saving;
    final profile = _profile;
    final name = ref.watch(assistantDisplayNameProvider);
    final tooLong = _editor.text.length > AssistantProfileStore.maxTextLength;
    final canSave = !_busy &&
        profile != null &&
        !tooLong &&
        _status != _ProfileStatus.conflict &&
        _status != _ProfileStatus.readFailed &&
        _editor.text != profile.text;
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap.sm,
            children: [
              const Center(child: AssistantAvatar(size: 72)),
              ListTile(
                key: const ValueKey('assistant-settings-name'),
                minTileHeight: 44,
                contentPadding: EdgeInsets.symmetric(horizontal: gap.xs),
                title: Text('名字', style: context.uiType(15)),
                subtitle: Text(name, style: context.captionStyle),
                trailing: Icon(Icons.chevron_right_rounded,
                    size: 18, color: colors.secondaryText),
                onTap: saving ? null : () => _editName(name),
              ),
              const ChatTopModelPicker(inAssistantSettings: true),
              if (profile != null)
                AppTextArea(
                  inputKey: const ValueKey('assistant-personality-editor'),
                  label: '性格',
                  controller: _editor,
                  readOnly: _busy,
                  minLines: 5,
                  maxLines: 10,
                  maxLength: AssistantProfileStore.maxTextLength,
                  hintText: '例如：直接给结论，有疑问时先问我。',
                  errorText: tooLong ? '请缩短设定后再保存。' : null,
                  onChanged: (_) => setState(() {}),
                ),
              if (_status != _ProfileStatus.ready) _feedback(),
              Divider(height: 1, color: colors.divider),
              ListTile(
                key: const ValueKey('assistant-settings-tasks'),
                minTileHeight: 44,
                contentPadding: EdgeInsets.symmetric(horizontal: gap.xs),
                title: Text('交办任务', style: context.uiType(15)),
                trailing: Icon(Icons.chevron_right_rounded,
                    size: 18, color: colors.secondaryText),
                onTap: saving ? null : _chooseTask,
              ),
            ],
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.md),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: gap.sm,
          children: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('assistant-personality-save'),
              onPressed: canSave ? _save : null,
              style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    ]);
  }
}

class _AssistantNameEditor extends ConsumerStatefulWidget {
  const _AssistantNameEditor({required this.name, required this.canWrite});

  final String name;
  final bool Function() canWrite;

  @override
  ConsumerState<_AssistantNameEditor> createState() =>
      _AssistantNameEditorState();
}

class _AssistantNameEditorState extends ConsumerState<_AssistantNameEditor> {
  late final _editor = TextEditingController(text: widget.name);
  bool _saving = false;
  String? _error;

  String get _name => _editor.text.trim();
  bool get _validLength =>
      _name.characters.length <= maxAssistantDisplayNameLength;
  bool get _canSave =>
      !_saving &&
      _validLength &&
      (_name.isEmpty ? defaultAssistantDisplayName : _name) != widget.name;

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    bool ownsEditor() =>
        mounted && ModalRoute.isCurrentOf(context) == true && widget.canWrite();
    if (!_canSave || !ownsEditor()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(assistantDisplayNameProvider.notifier).save(
            _editor.text,
            canWrite: ownsEditor,
          );
      if (mounted &&
          ModalRoute.isCurrentOf(context) == true &&
          widget.canWrite()) {
        Navigator.pop(context);
      }
    } on ArgumentError {
      if (mounted) setState(() => _error = '请使用单行名字。');
    } catch (_) {
      if (mounted) setState(() => _error = '暂时无法保存名字，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
      child: Column(
        spacing: gap.md,
        children: [
          AppTextInputField(
            inputKey: const ValueKey('assistant-name-editor'),
            label: '名字',
            hintText: defaultAssistantDisplayName,
            controller: _editor,
            enabled: !_saving,
            textInputAction: TextInputAction.done,
            errorText: _validLength
                ? _error
                : '名字最多 $maxAssistantDisplayNameLength 个字。',
            onFieldSubmitted: (_) => _save(),
            onChanged: (_) => setState(() => _error = null),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text('留空时使用「$defaultAssistantDisplayName」。',
                style: context.captionStyle),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              spacing: gap.sm,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                AppAsyncButton(
                  key: const ValueKey('assistant-name-save'),
                  label: '保存名字',
                  busyLabel: '正在保存',
                  busy: _saving,
                  onPressed: _canSave ? _save : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
