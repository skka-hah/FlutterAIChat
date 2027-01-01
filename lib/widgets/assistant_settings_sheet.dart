import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/settings_page.dart';
import '../providers/assistant_task_providers.dart';
import '../providers/memory_providers.dart';
import '../services/assistant_profile_store.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'assistant_avatar.dart';
import 'assistant_tasks_panel.dart';
import 'chat_top_model_picker.dart';
import 'confirm_dialog.dart';
import 'settings/memory_settings_sheet.dart';
import 'settings/settings_activity.dart';
import 'shared/app_alert.dart';
import 'shared/app_async_button.dart';
import 'shared/app_bottom_sheet.dart';
import 'shared/app_fields.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_settings_row.dart';
import 'shared/app_surface.dart';

/// Opens the assistant overview and returns the selected task, if any.
Future<int?> showAssistantSettingsSheet(
  BuildContext context, {
  required AssistantProfileStore store,
  required bool Function() canWrite,
}) =>
    showAppBottomSheet<int>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '设置',
      body: _AssistantSettingsSheet(store: store, canWrite: canWrite),
    );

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
  late Future<AssistantProfile> _profile = widget.store.read();

  bool get _current => mounted && ModalRoute.isCurrentOf(context) == true;

  Future<void> _chooseTask() async {
    if (!_current) return;
    final id = await showAssistantTasksPanel(context);
    if (mounted && _current && id != null) Navigator.pop(context, id);
  }

  Future<void> _openMemory() async {
    if (!_current) return;
    await showMemorySettingsSheet(context);
  }

  Future<void> _openCapabilities() async {
    if (!_current) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
    if (mounted) {
      ref.invalidate(assistantCapabilitiesSummaryProvider);
    }
  }

  void _editName(String name) {
    if (!_current) return;
    showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      enableDrag: false,
      title: '改名字',
      body: _AssistantNameEditor(name: name, canWrite: widget.canWrite),
    );
  }

  Future<void> _editPersonality(AssistantProfile profile) async {
    if (!_current) return;
    final saved = await showAppBottomSheet<AssistantProfile>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      enableDrag: false,
      title: '编辑性格',
      body: _PersonalityEditor(
        initial: profile,
        store: widget.store,
        canWrite: widget.canWrite,
      ),
    );
    if (!mounted) return;
    // A dismissed draft may have conflicted with a newer external revision.
    _refresh(saved);
  }

  void _refresh([AssistantProfile? saved]) {
    final updated = saved == null ? widget.store.read() : Future.value(saved);
    setState(() {
      _profile = updated;
    });
  }

  Widget _personalityRow(
      BuildContext context, AsyncSnapshot<AssistantProfile> snapshot) {
    if (snapshot.hasError && snapshot.connectionState == ConnectionState.done) {
      return AppAlert(
        message: '暂时无法读取性格。',
        action: TextButton(
          onPressed: _refresh,
          child: const Text('重试'),
        ),
      );
    }
    final profile = snapshot.data;
    if (profile == null) {
      return const SizedBox(
        height: 74,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: SettingsActivity(label: '正在读取性格'),
        ),
      );
    }
    return AppSettingsRow(
      key: const ValueKey('assistant-settings-personality'),
      title: '性格',
      description: profile.text.trim().isEmpty ? '未设置' : profile.text,
      onTap: () => _editPersonality(profile),
    );
  }

  Widget? _activeTasksBadge(AssistantActiveTaskSummary summary) {
    final awaiting = summary.awaitingUserCount;
    final inProgress = summary.runningCount + summary.queuedCount;
    if (awaiting > 0) {
      return AppBadge(
        label: '$awaiting 项待处理',
        tone: AppBadgeTone.warning,
      );
    }
    if (inProgress > 0) {
      return AppBadge(
        label: '$inProgress 项进行中',
        tone: AppBadgeTone.active,
      );
    }
    return null;
  }

  Widget _memoryRow() {
    final hasMemoryStore = ref.watch(memoryStoreProvider) != null;
    ({bool recall, bool save})? access;
    if (hasMemoryStore) {
      try {
        access = ref.watch(memoryAccessProvider);
      } on UnimplementedError {
        access = null;
      }
    }
    final (label, tone) = !hasMemoryStore
        ? ('当前设备不支持', AppBadgeTone.neutral)
        : switch (access) {
            (recall: true, save: true) => (
                '已开启召回 · 自动记录',
                AppBadgeTone.success
              ),
            (recall: true, save: false) => ('已开启召回', AppBadgeTone.active),
            (recall: false, save: true) => ('自动记录', AppBadgeTone.active),
            _ => ('未开启', AppBadgeTone.neutral),
          };
    return AppSettingsRow(
      key: const ValueKey('assistant-settings-memory'),
      title: '长期记忆',
      description: '小伴记住的事与跨对话召回',
      trailing: AppBadge(label: label, tone: tone),
      onTap: hasMemoryStore ? _openMemory : null,
    );
  }

  Widget _capabilitiesRow() {
    final summary = ref.watch(assistantCapabilitiesSummaryProvider).valueOrNull;
    final description = summary == null
        ? 'MCP、Skills 与日历工具概览'
        : 'MCP ${summary.connectedMcpCount > 0 ? '${summary.connectedMcpCount} 已连接' : '未连接'}'
            ' · Skills ${summary.enabledSkillCount} 个'
            ' · 日历${summary.calendarAvailable ? '可用' : '不可用'}';
    final badge = summary == null
        ? null
        : summary.connectedMcpCount > 0 || summary.enabledSkillCount > 0
            ? AppBadge(
                label:
                    '${summary.connectedMcpCount + summary.enabledSkillCount} 项扩展',
                tone: AppBadgeTone.success,
              )
            : AppBadge(
                label: summary.calendarAvailable ? '基础可用' : '待配置',
                tone: AppBadgeTone.neutral,
              );
    return AppSettingsRow(
      key: const ValueKey('assistant-settings-capabilities'),
      title: '可用能力',
      description: description,
      trailing: badge,
      onTap: _openCapabilities,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final name = ref.watch(assistantDisplayNameProvider);
    final activeTasks = ref.watch(assistantActiveTaskSummaryProvider);
    final divider = Divider(height: 1, color: colors.divider);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.xl, 2, gap.xl, gap.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: const ValueKey('assistant-settings-name'),
            button: true,
            child: AppPressFeedback(
                pressedScale: 1,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(colors.core.radius.md)),
                child: InkWell(
                  highlightColor: Colors.transparent,
                  borderRadius: BorderRadius.circular(colors.core.radius.md),
                  onTap: () => _editName(name),
                  child: Row(
                    spacing: gap.md,
                    children: [
                      const AssistantAvatar(size: 56),
                      Expanded(
                        child: Text(name,
                            style: context.uiType(19, weight: FontWeight.w600)),
                      ),
                      Padding(
                        padding: EdgeInsetsDirectional.only(end: gap.sm),
                        child: Text('改名字',
                            style: context.uiType(14, weight: FontWeight.w600)),
                      ),
                    ],
                  ),
                )),
          ),
          SizedBox(height: gap.lg),
          divider,
          const ChatTopModelPicker(inAssistantSettings: true),
          FutureBuilder<AssistantProfile>(
              future: _profile, builder: _personalityRow),
          divider,
          AppSettingsRow(
            key: const ValueKey('assistant-settings-tasks'),
            title: '已交办的任务',
            trailing: _activeTasksBadge(activeTasks),
            onTap: _chooseTask,
          ),
          divider,
          Padding(
            padding: EdgeInsets.only(top: gap.md, bottom: gap.xxs),
            child: Text(
              '能力与记忆',
              style: context.uiText(
                AppTextRole.micro,
                color: colors.secondaryText,
                weight: FontWeight.w600,
              ),
            ),
          ),
          _memoryRow(),
          _capabilitiesRow(),
        ],
      ),
    );
  }
}

Future<bool> _confirmDiscard(BuildContext context,
    {bool reload = false}) async {
  if (ModalRoute.isCurrentOf(context) != true) return false;
  var confirmed = false;
  await showDialog<void>(
    context: context,
    builder: (_) => ConfirmDialog(
      title: '放弃修改？',
      content: reload ? '载入最新性格会替换当前草稿。' : '离开后，未保存的修改将丢失。',
      cancelText: '继续编辑',
      confirmText: reload ? '载入最新' : '放弃修改',
      onConfirm: () => confirmed = true,
    ),
  );
  return confirmed &&
      context.mounted &&
      ModalRoute.isCurrentOf(context) == true;
}

/// The close button, barrier and system back all use the same draft check.
/// Native sheet drags bypass maybePop, so only these editors disable dragging.
class _DraftGuard extends StatelessWidget {
  const _DraftGuard(
      {required this.busy, required this.dirty, required this.child});

  final bool busy;
  final bool dirty;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
        canPop: !busy && !dirty,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop || busy || !dirty) return;
          if (await _confirmDiscard(context) && context.mounted) {
            Navigator.pop(context);
          }
        },
        child: child,
      );
}

enum _EditStatus { ready, saving, conflict, loading, readFailed, saveFailed }

class _PersonalityEditor extends StatefulWidget {
  const _PersonalityEditor({
    required this.initial,
    required this.store,
    required this.canWrite,
  });

  final AssistantProfile initial;
  final AssistantProfileStore store;
  final bool Function() canWrite;

  @override
  State<_PersonalityEditor> createState() => _PersonalityEditorState();
}

class _PersonalityEditorState extends State<_PersonalityEditor> {
  late AssistantProfile _profile = widget.initial;
  late final _editor = TextEditingController(text: _profile.text);
  _EditStatus _status = _EditStatus.ready;
  final _feedbackKey = GlobalKey();

  bool get _dirty => _editor.text != _profile.text;
  bool get _tooLong =>
      _editor.text.length > AssistantProfileStore.maxTextLength;
  bool get _busy =>
      _status == _EditStatus.saving || _status == _EditStatus.loading;
  bool get _canSave =>
      _dirty &&
      !_tooLong &&
      (_status == _EditStatus.ready || _status == _EditStatus.saveFailed);

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  void _showFailure(_EditStatus status) {
    if (!mounted) return;
    setState(() => _status = status);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _feedbackKey.currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: 1);
    });
  }

  Future<void> _reload() async {
    if (_busy || (_dirty && !await _confirmDiscard(context, reload: true))) {
      return;
    }
    if (!mounted) return;
    setState(() => _status = _EditStatus.loading);
    try {
      final profile = await widget.store.read();
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _editor.text = profile.text;
        _status = _EditStatus.ready;
      });
    } catch (_) {
      _showFailure(_EditStatus.readFailed);
    }
  }

  Future<void> _save() async {
    if (!_canSave || ModalRoute.isCurrentOf(context) != true) return;
    setState(() => _status = _EditStatus.saving);
    try {
      final saved = await widget.store.save(
        _editor.text,
        expectedRevision: _profile.revision,
        canWrite: () => mounted && widget.canWrite(),
      );
      if (!mounted) return;
      if (ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context, saved);
      } else {
        setState(() {
          _profile = saved;
          _status = _EditStatus.ready;
        });
      }
    } on AssistantProfileConflict {
      _showFailure(_EditStatus.conflict);
    } catch (_) {
      _showFailure(_EditStatus.saveFailed);
    }
  }

  Widget? _feedback() => switch (_status) {
        _EditStatus.loading => const SettingsActivity(label: '正在读取性格'),
        _EditStatus.conflict || _EditStatus.readFailed => AppAlert(
            message: _status == _EditStatus.conflict
                ? '设定已在别处更新，当前草稿已保留。'
                : '暂时无法读取性格，当前草稿已保留。',
            action: TextButton(onPressed: _reload, child: const Text('载入最新')),
          ),
        _EditStatus.saveFailed => const AppAlert(message: '暂时无法保存，请重试。'),
        _EditStatus.ready || _EditStatus.saving => null,
      };

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return _DraftGuard(
      busy: _busy,
      dirty: _dirty,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(gap.xl, gap.sm, gap.xl, gap.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap.xs,
                children: [
                  AppTextArea(
                    inputKey: const ValueKey('assistant-personality-editor'),
                    label: '希望我怎么和你交流？',
                    controller: _editor,
                    readOnly: _busy,
                    minLines: 5,
                    maxLines: 10,
                    maxLength: AssistantProfileStore.maxTextLength,
                    hintText: '例如：直接给结论，有疑问时先问我。',
                    errorText: _tooLong ? '请缩短设定后再保存。' : null,
                    onChanged: (_) => setState(() {
                      if (_status == _EditStatus.saveFailed) {
                        _status = _EditStatus.ready;
                      }
                    }),
                  ),
                  if (_feedback() case final feedback?)
                    KeyedSubtree(key: _feedbackKey, child: feedback),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(gap.xl, gap.sm, gap.xl, gap.lg),
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: AppAsyncButton(
                key: const ValueKey('assistant-personality-save'),
                label: '保存性格',
                busyLabel: '正在保存',
                busy: _status == _EditStatus.saving,
                onPressed: _canSave ? _save : null,
              ),
            ),
          ),
        ],
      ),
    );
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
  bool get _dirty =>
      (_name.isEmpty ? defaultAssistantDisplayName : _name) != widget.name;
  bool get _canSave => !_saving && _validLength && _dirty;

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
    return _DraftGuard(
      busy: _saving,
      dirty: _dirty,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(gap.xl, gap.sm, gap.xl, gap.lg),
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
                    onPressed:
                        _saving ? null : () => Navigator.maybePop(context),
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
      ),
    );
  }
}
