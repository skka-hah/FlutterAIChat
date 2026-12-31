import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/active_turn_status_presentation.dart';
import '../../models/chat/assistant_turn_block.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat/turn_presentation.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/core/tool_display_names.dart';
import '../animations/action_mark.dart';
import '../animations/tool_action_glyph.dart';
import 'turn_presentation_sheet.dart';
import 'viewport_geometry.dart';
import '../shared/app_pressable.dart';

/// One disclosure target for contiguous reasoning, plans and tool activity.
class ProcessGroup extends ConsumerWidget {
  const ProcessGroup({
    super.key,
    required this.process,
    this.activeStatus,
    this.buildStatus,
    required this.identity,
    required this.buildTool,
  });

  final TurnProcess process;

  /// Only the current timeline tail receives live status. A visible preview
  /// alone can also be a restored reasoning-only turn.
  final ActiveTurnStatusPresentation? activeStatus;

  /// In a compact preview the live line can also carry the tool target.
  final Widget Function(String? target)? buildStatus;
  final String identity;
  final Widget Function(BuildContext, WidgetRef, AssistantTurnBlock) buildTool;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final gap = spec.core.spacing;
    final provider = processDisclosureProvider;
    final override = ref.watch(provider.select((state) => state[identity]));
    final view = process.view(ref.watch(turnPresentationModeProvider),
        override ?? ProcessDisclosure.automatic);
    final expanded = view == ProcessView.expanded;
    final calls = process.toolCalls;
    final activePhase = activeStatus?.phase;
    // The inline or floating status owns the running animation when present.
    final animateHeader = buildStatus == null &&
        process.previewing &&
        (activePhase == ActiveTurnStatusPhase.thinking ||
            activePhase == ActiveTurnStatusPhase.planning ||
            activePhase == ActiveTurnStatusPhase.executingTool);

    void toggle() {
      final notifier = ref.read(provider.notifier);
      notifier.state = {
        ...notifier.state,
        identity:
            expanded ? ProcessDisclosure.collapsed : ProcessDisclosure.expanded
      };
    }

    // A single live step already has a status line. Keep its target there
    // instead of drawing two identical animations in adjacent rows.
    final last = process.blocks.lastOrNull?.workflowSteps?.lastOrNull;
    final liveStep = view == ProcessView.preview &&
            buildStatus != null &&
            activePhase == ActiveTurnStatusPhase.executingTool &&
            last?.status == ToolWorkflowStepStatus.running &&
            last?.toolName == activeStatus?.toolName
        ? last
        : null;
    final body = switch (view) {
      ProcessView.collapsed => const SizedBox.shrink(),
      ProcessView.preview => _preview(context, liveStep),
      ProcessView.expanded => _details(context, ref),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(
        button: true,
        expanded: expanded,
        onLongPressHint: '切换对话过程显示模式',
        child: AppPressable(
          inkKey: ValueKey('process-header-$identity'),
          onTap: toggle,
          onLongPress: () => showTurnPresentationSheet(context, ref),
          borderRadius: BorderRadius.circular(spec.core.radius.sm),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: gap.sm),
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(children: [
              ActionMark(
                glyph: calls == 0 ? ActionGlyph.thinking : ActionGlyph.process,
                running: animateHeader,
              ),
              SizedBox(width: gap.xs),
              Flexible(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: gap.xs,
                  children: [
                    Text(calls == 0 ? '思考过程' : '执行过程',
                        style: context.uiType(13,
                            color: spec.secondaryText,
                            weight: FontWeight.w500)),
                    if (calls > 0)
                      Text('$calls 次工具调用', style: context.captionStyle),
                  ],
                ),
              ),
              SizedBox(width: gap.xxs),
              AnimatedRotation(
                key: ValueKey(MediaQuery.disableAnimationsOf(context)),
                turns: expanded ? .25 : 0,
                duration: context.motionDuration(motion.standard),
                curve: motion.easeOut,
                child: Icon(LucideIcons.chevronRight,
                    size: 17, color: spec.secondaryText),
              ),
            ]),
          ),
        ),
      ),
      _ProcessBody(view: view, body: body),
      if (buildStatus != null)
        buildStatus!(liveStep == null ? null : _target(liveStep.details)),
    ]);
  }

  Widget _details(BuildContext context, WidgetRef ref) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final block in process.blocks)
        if (block.toolResult != null || block.workflowSteps != null)
          KeyedSubtree(
              key: ValueKey(block.id), child: buildTool(context, ref, block))
        else
          Container(
            margin: EdgeInsets.fromLTRB(gap.lg, 0, gap.sm, gap.xs),
            padding: EdgeInsets.only(left: gap.md),
            decoration: BoxDecoration(
                border:
                    Border(left: BorderSide(color: spec.divider, width: 2))),
            child: SelectableText(_processText(block),
                style: context
                    .uiType(14, color: spec.secondaryText)
                    .copyWith(height: 1.55)),
          ),
    ]);
  }

  String _processText(AssistantTurnBlock block) => [
        block.reasoningText,
        block.text
      ].whereType<String>().where((text) => text.trim().isNotEmpty).join('\n');

  String _stepLabel(String tool, Map<String, dynamic> data) {
    final name = resolveToolDisplayName(tool);
    final target = _target(data);
    return target == null ? name : '$name · $target';
  }

  String? _target(Map<String, dynamic> data) {
    final path = data['filePath'] ?? data['file_path'];
    final url = data['url'];
    final host = url is String ? Uri.tryParse(url)?.host : null;
    final target = path is String
        ? workspaceDisplayPath(path).split('/').last
        : data['query'] ?? data['pattern'] ?? data['title'] ?? host;
    return target is String && target.trim().isNotEmpty ? target.trim() : null;
  }

  Widget _preview(BuildContext context, ToolWorkflowStep? liveStep) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final lines =
        <({String text, String tool, ToolWorkflowStepStatus status})>[];
    // The header covers reasoning and plans. Keep their original text in
    // details and reserve preview space for structured tool activity.
    // Count the separate live line against the three-line preview limit.
    final limit = liveStep == null ? 3 : 2;
    for (final block in process.blocks.reversed) {
      if (lines.length == limit) break;
      final steps = block.workflowSteps;
      final result = block.toolResult;
      if (steps != null) {
        for (final step in steps.reversed) {
          if (lines.length == limit) break;
          if (identical(step, liveStep)) continue;
          lines.add((
            text: _stepLabel(step.toolName, step.details),
            tool: step.toolName,
            status: step.status
          ));
        }
      } else if (result != null) {
        lines.add((
          text: _stepLabel(result.toolName, result.data),
          tool: result.toolName,
          status: ToolWorkflowStepStatus.completed,
        ));
      }
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.sm),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final line in lines.reversed)
          Padding(
            padding: EdgeInsets.only(bottom: gap.xs),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: 18,
                  height: 19,
                  child: Center(
                    child: ActionMark(
                      glyph: toolActionGlyph(line.tool),
                      size: 16,
                      running: activeStatus == null &&
                          buildStatus == null &&
                          line.status == ToolWorkflowStepStatus.running,
                      color: switch (line.status) {
                        ToolWorkflowStepStatus.completed =>
                          spec.workflowSuccess,
                        ToolWorkflowStepStatus.running => spec.workflowRunning,
                        _ => null,
                      },
                    ),
                  )),
              SizedBox(width: gap.xs),
              Expanded(
                  child: Text(line.text,
                      maxLines: lines.length == 1 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(13, color: spec.secondaryText))),
            ]),
          ),
      ]),
    );
  }
}

/// Keep an already visible answer still when the preview above it disappears.
class _ProcessBody extends StatefulWidget {
  const _ProcessBody({required this.view, required this.body});

  final ProcessView view;
  final Widget body;

  @override
  State<_ProcessBody> createState() => _ProcessBodyState();
}

class _ProcessBodyState extends State<_ProcessBody> {
  final _content = GlobalKey();
  Widget? _closing;
  bool _offscreenCollapse = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _closing = null;
  }

  @override
  void didUpdateWidget(_ProcessBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view == widget.view) return;
    _offscreenCollapse = false;
    _closing = null;
    if (widget.view != ProcessView.collapsed) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.height == 0) return;
    if (oldWidget.view == ProcessView.preview) _preserveAnswerPosition(box);
    if (!_offscreenCollapse && !MediaQuery.disableAnimationsOf(context)) {
      _closing = oldWidget.body;
      // Consecutive size changes may settle immediately without an onEnd.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _closing != null && context.size?.height == 0) {
          _clearClosing();
        }
      });
    }
  }

  void _clearClosing() {
    if (_closing != null) setState(() => _closing = null);
  }

  void _preserveAnswerPosition(RenderBox box) {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null || position.isScrollingNotifier.value) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final top = viewport.measuredLeadingOffset(box);
    if (top == null) return;
    final bottom = top + box.size.height;
    if (!bottom.isFinite || bottom > position.pixels) return;
    _offscreenCollapse = true;
    final pixels = position.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_offscreenCollapse) return;
      // Restore the zero-height animation host before the next manual tap.
      setState(() => _offscreenCollapse = false);
      if (position.isScrollingNotifier.value || position.pixels != pixels) {
        return;
      }
      final current = context.findRenderObject();
      if (current is! RenderBox || !current.attached || !current.hasSize) {
        return;
      }
      final newTop = viewport.measuredLeadingOffset(current);
      if (newTop == null) return;
      final delta = newTop + current.size.height - bottom;
      if (delta.isFinite && delta < -0.5) {
        position.jumpTo((pixels + delta)
            .clamp(position.minScrollExtent, position.maxScrollExtent));
      }
    });
  }

  Widget _body() {
    final closed = widget.view == ProcessView.collapsed;
    if (closed && _closing == null) return widget.body;
    // Keep one subtree when reversing or toggling reduced motion. The closing
    // body still paints inside the shrinking clip but relinquishes input now.
    return TickerMode(
      key: _content,
      enabled: !closed,
      child: ExcludeFocus(
        excluding: closed,
        child: ExcludeSemantics(
          excluding: closed,
          child: IgnorePointer(
            ignoring: closed,
            child: Align(
              alignment: AlignmentDirectional.topStart,
              heightFactor: closed ? 0 : 1,
              child: _closing ?? widget.body,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = _body();
    if (_offscreenCollapse || MediaQuery.disableAnimationsOf(context)) {
      return body;
    }
    final motion = context.appThemeSpec.core.motion;
    return ClipRect(
      child: AnimatedSize(
        duration:
            widget.view == ProcessView.preview ? motion.quick : motion.standard,
        curve: motion.easeOut,
        alignment: AlignmentDirectional.topStart,
        clipBehavior: Clip.none,
        onEnd: _clearClosing,
        child: body,
      ),
    );
  }
}
