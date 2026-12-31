import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../services/assistant_task_service.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/welcome_art.dart';
import '../assistant_avatar.dart';
import '../assistant_tasks_panel.dart';
import '../composer_primary_button.dart';
import '../shared/app_alert.dart';
import '../shared/app_async_button.dart';
import '../shared/app_carousel.dart';
import '../shared/app_chat_icons.dart';
import '../shared/app_choice_group.dart';
import '../shared/app_choice_tile.dart';
import '../shared/app_command.dart';
import '../shared/app_drag_to_collapse.dart';
import '../shared/app_empty.dart';
import '../shared/app_fields.dart';
import '../shared/app_item.dart';
import '../shared/app_menu.dart';
import '../shared/app_skeleton.dart';
import '../shared/app_status_indicator.dart';
import '../shared/app_surface.dart';
import '../tool_renderers/file_tool_result_surface.dart';

/// A simulated handoff using the real receipt, handle and file disclosure.
/// Manual stages remain visible until explicitly changed.
class TaskInteractionSample extends StatefulWidget {
  const TaskInteractionSample({super.key});

  @override
  State<TaskInteractionSample> createState() => _TaskInteractionSampleState();
}

class _TaskInteractionSampleState extends State<TaskInteractionSample> {
  AssistantTaskViewStatus _stage = AssistantTaskViewStatus.awaitingUser;
  bool _expanded = true;
  bool _lake = true;
  Timer? _finish;

  void _select(AssistantTaskViewStatus value) {
    _finish?.cancel();
    setState(() {
      _stage = value;
      _expanded = true;
    });
  }

  void _play() {
    _select(AssistantTaskViewStatus.running);
    _finish = Timer(context.appThemeSpec.core.motion.sweep * 2,
        () => _select(AssistantTaskViewStatus.completed));
  }

  @override
  void dispose() {
    _finish?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: gap.lg,
      children: [
        AppChoiceGroup<AssistantTaskViewStatus>(
          value: _stage,
          options: const {
            AssistantTaskViewStatus.awaitingUser: '待处理',
            AssistantTaskViewStatus.running: '执行中',
            AssistantTaskViewStatus.completed: '完成',
            AssistantTaskViewStatus.failed: '失败',
          },
          onChanged: _select,
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: spec.userBubbleSurface,
              borderRadius: BorderRadius.circular(spec.core.radius.lg),
            ),
            child: Padding(
              padding: EdgeInsets.all(gap.md),
              child: Text('帮我规划周末去杭州的两日行程', style: context.uiType(15)),
            ),
          ),
        ),
        Row(children: [
          const AssistantAvatarButton(size: 52),
          Expanded(
              child: AssistantTaskRow(
                  title: '杭州两日行程', status: _stage, onTap: null)),
        ]),
        if (_stage == AssistantTaskViewStatus.awaitingUser) ...[
          if (_expanded) ...[
            Text('下拉手柄收起，轻拉松手回位。', style: context.captionStyle),
            _panel(context),
          ] else
            OutlinedButton.icon(
                onPressed: () => setState(() => _expanded = true),
                icon: Icon(AppChatIcon.pending.icon),
                label: const Text('继续处理 1 项')),
        ] else if (_stage == AssistantTaskViewStatus.running)
          Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                  onPressed: () =>
                      _select(AssistantTaskViewStatus.awaitingUser),
                  child: const Text('停止演示')))
        else if (_stage == AssistantTaskViewStatus.failed)
          AppAlert(
            message: '未能生成行程，已保留你的选择。',
            action: TextButton(onPressed: _play, child: const Text('重试')),
          )
        else
          FileToolResultSurface(
            toolName: 'Write',
            filePath: '周末行程.md',
            statusText: '已写入',
            child: Padding(
              padding: EdgeInsets.all(gap.sm),
              child: Text(
                  _lake
                      ? '周六　断桥 → 白堤 → 孤山\n周日　龙井村 → 九溪烟树'
                      : '周六　南宋御街 → 河坊街\n周日　小河直街 → 拱宸桥',
                  style: context.uiType(15)),
            ),
          ),
      ],
    );
  }

  Widget _panel(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return ClipRect(
      child: AppDragToCollapse(
        entranceOffset: gap.xl,
        onCollapsed: () => setState(() => _expanded = false),
        builder: (context, handle, collapse, moving) => AppSurface(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            handle(Stack(alignment: Alignment.center, children: [
              Container(
                  key: const ValueKey('motion-task-grip'),
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                      color: spec.secondaryText.withValues(alpha: .25),
                      borderRadius:
                          BorderRadius.circular(spec.core.radius.pill))),
              Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: IconButton(
                      tooltip: '收起任务示例',
                      onPressed: collapse,
                      icon: const Icon(LucideIcons.chevronDown))),
            ])),
            Padding(
              padding: EdgeInsets.fromLTRB(gap.md, 0, gap.md, gap.md),
              child: AbsorbPointer(
                  absorbing: moving,
                  child: ExcludeFocus(
                      excluding: moving,
                      child: ExcludeSemantics(
                          excluding: moving,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: gap.xs,
                            children: [
                              Text('这次更想怎么逛？', style: context.sectionTitle),
                              for (final isLake in [true, false])
                                AppChoiceTile(
                                    title: isLake ? '湖畔漫步' : '老街寻味',
                                    compact: true,
                                    selected: _lake == isLake,
                                    onSelect: () =>
                                        setState(() => _lake = isLake)),
                              FilledButton(
                                  onPressed: _play, child: const Text('生成行程')),
                            ],
                          )))),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Demonstrates controlled inputs, error recovery and action feedback in place.
class ControlSamples extends StatefulWidget {
  const ControlSamples({super.key});

  @override
  State<ControlSamples> createState() => _ControlSamplesState();
}

enum _ListState { loading, empty, error, ready }

class _ControlSamplesState extends State<ControlSamples> {
  _ListState _view = _ListState.ready;
  final _text = TextEditingController();
  bool _edited = false;
  bool _busy = false;
  bool _saved = false;
  bool _stop = false;
  int _page = 0;
  final _commands = OverlayPortalController();
  final _field = GlobalKey();
  Timer? _timer;

  void _save() {
    if (_busy || _text.text.trim().isEmpty) return;
    setState(() => _busy = true);
    _timer = Timer(context.appThemeSpec.core.motion.sweep, () {
      setState(() {
        _busy = false;
        _saved = true;
      });
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final empty = _text.text.trim().isEmpty;
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: gap.md,
        children: [
          Text('目录与反馈', style: context.sectionTitle),
          AppChoiceGroup<_ListState>(
              value: _view,
              options: const {
                _ListState.ready: '列表',
                _ListState.loading: '加载',
                _ListState.empty: '空态',
                _ListState.error: '失败',
              },
              onChanged: (view) => setState(() => _view = view)),
          switch (_view) {
            _ListState.ready => AppSurface(
                  child: AppItem(
                leading: Icon(AppChatIcon.conversationFiles.icon),
                title: '出行资料',
                description: '点按查看空目录',
                onTap: () => setState(() => _view = _ListState.empty),
              )),
            _ListState.loading => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: gap.sm,
                  children: const [
                    AppStatusIndicator(
                        phase: AppStatusPhase.running, label: '正在整理文件'),
                    AppSkeleton(height: 16, widthFactor: .55),
                    AppSkeleton(height: 12, widthFactor: .83),
                  ]),
            _ListState.empty => AppEmpty(
                title: '暂无文件',
                action: TextButton(
                    onPressed: () => setState(() => _view = _ListState.ready),
                    child: const Text('返回目录'))),
            _ListState.error => AppAlert(
                message: '暂时无法读取文件',
                action: TextButton(
                    onPressed: () => setState(() => _view = _ListState.ready),
                    child: const Text('重试'))),
          },
          Divider(height: gap.lg, color: spec.divider),
          Row(children: [
            Expanded(child: Text('图标切换', style: context.sectionTitle)),
            ComposerPrimaryButton(
              showStop: _stop,
              tooltip: _stop ? '切换为发送' : '切换为停止',
              onPressed: () => setState(() => _stop = !_stop),
            ),
          ]),
          Focus(
            canRequestFocus: false,
            onFocusChange: (focused) {
              if (!focused && _commands.isShowing) _commands.hide();
            },
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent ||
                  event.logicalKey != LogicalKeyboardKey.escape ||
                  !_commands.isShowing) {
                return KeyEventResult.ignored;
              }
              _commands.hide();
              return KeyEventResult.handled;
            },
            child: OverlayPortal(
              controller: _commands,
              overlayChildBuilder: _suggestions,
              child: AppTextArea(
                key: _field,
                label: '备注',
                inputKey: const ValueKey('sample-note'),
                controller: _text,
                minLines: 2,
                maxLines: 4,
                maxLength: 80,
                hintText: '输入 / 试用补全',
                readOnly: _busy,
                errorText: _edited && empty ? '请输入备注' : null,
                onChanged: (text) {
                  setState(() {
                    _edited = true;
                    _saved = false;
                  });
                  if (text == '/') {
                    _commands.show();
                  } else {
                    _commands.hide();
                  }
                },
              ),
            ),
          ),
          AppAsyncButton(
              label: _saved ? '已保存' : '保存示例',
              busyLabel: '正在保存',
              busy: _busy,
              onPressed: empty || _saved ? null : _save),
          Divider(height: gap.lg, color: spec.divider),
          Row(children: [
            Expanded(child: Text('滑动查看问候插画', style: context.sectionTitle)),
            Text(const ['清晨', '午后', '夜晚'][_page], style: context.captionStyle),
          ]),
          SizedBox(
            height: WelcomeArt.extent.height,
            child: AppCarousel(
              itemCount: WelcomeScene.values.length,
              onPageChanged: (index) => setState(() => _page = index),
              itemBuilder: (_, index) => Center(
                  child: WelcomeArt(
                      scene: WelcomeScene.values[index], progress: 1)),
            ),
          ),
        ]);
  }

  Widget _suggestions(BuildContext context) => AppCommand<String>(
        semanticLabel: '备注示例',
        anchorBuilder: () {
          final box = _field.currentContext!.findRenderObject()! as RenderBox;
          final overlay =
              Overlay.of(context).context.findRenderObject()! as RenderBox;
          return box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
        },
        items: const [
          AppMenuItem(value: '午后沿湖散步', label: '湖畔漫步'),
          AppMenuItem(value: '上午逛河坊街', label: '老街寻味'),
        ],
        onDismiss: _commands.hide,
        onSelected: (value) {
          _commands.hide();
          if (_text.text != '/' || _busy) return;
          _text.value = TextEditingValue(
              text: value,
              selection: TextSelection.collapsed(offset: value.length));
        },
      );
}
