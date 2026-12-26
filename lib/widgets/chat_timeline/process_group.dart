import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/assistant_turn_block.dart';
import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat/turn_presentation.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../tools/core/tool_display_names.dart';
import 'turn_presentation_sheet.dart';

/// One disclosure target for contiguous reasoning, plans and tool activity.
class ProcessGroup extends ConsumerWidget {
  const ProcessGroup({
    super.key,
    required this.process,
    required this.identity,
    required this.buildTool,
  });

  final TurnProcess process;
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
    void toggle() {
      final notifier = ref.read(provider.notifier);
      notifier.state = {
        ...notifier.state,
        identity:
            expanded ? ProcessDisclosure.collapsed : ProcessDisclosure.expanded
      };
    }

    final body = switch (view) {
      ProcessView.collapsed => const SizedBox.shrink(),
      ProcessView.preview => _preview(context),
      ProcessView.expanded => _details(context, ref),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(
        button: true,
        expanded: expanded,
        onLongPressHint: '切换对话过程显示模式',
        child: InkWell(
          key: ValueKey('process-header-$identity'),
          onTap: toggle,
          onLongPress: () => showTurnPresentationSheet(context, ref),
          borderRadius: BorderRadius.circular(spec.core.radius.sm),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: gap.sm),
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(children: [
              Icon(
                  calls == 0
                      ? Icons.auto_awesome_outlined
                      : Icons.account_tree_outlined,
                  color: spec.secondaryText,
                  size: 16),
              SizedBox(width: gap.xs),
              Flexible(
                  child: Text(calls == 0 ? '思考过程' : '执行过程',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiType(13,
                          color: spec.secondaryText, weight: FontWeight.w500))),
              if (calls > 0) ...[
                SizedBox(width: gap.xs),
                Text('$calls 次工具调用', style: context.captionStyle),
              ],
              SizedBox(width: gap.xxs),
              AnimatedRotation(
                turns: expanded ? .25 : 0,
                duration: context.motionDuration(motion.quick),
                curve: motion.easeOut,
                child: Icon(Icons.chevron_right_rounded,
                    size: 17, color: spec.secondaryText),
              ),
            ]),
          ),
        ),
      ),
      _ProcessBody(view: view, body: body),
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
    final path = data['filePath'] ?? data['file_path'];
    final target = path is String
        ? path.split('/').last
        : data['query'] ?? data['pattern'] ?? data['title'];
    return target is String && target.trim().isNotEmpty
        ? '$name · ${target.trim()}'
        : name;
  }

  Widget _preview(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final lines = <({String text, bool? completed})>[];
    // Walk only the newest steps, including parallel calls merged in one block.
    for (final block in process.blocks.reversed) {
      if (lines.length == 3) break;
      final steps = block.workflowSteps;
      final result = block.toolResult;
      if (steps != null) {
        for (final step in steps.reversed.take(3 - lines.length)) {
          lines.add((
            text: _stepLabel(step.toolName, step.details),
            completed: step.status == ToolWorkflowStepStatus.completed
          ));
        }
      } else if (result != null) {
        lines.add(
            (text: _stepLabel(result.toolName, result.data), completed: true));
      } else {
        lines.add((text: _processText(block), completed: null));
      }
    }
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.sm),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final line in lines.reversed)
          Padding(
            padding: EdgeInsets.only(bottom: gap.xs),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: 16,
                  height: 19,
                  child: line.completed == null
                      ? Center(child: Container(width: 2, color: spec.divider))
                      : Icon(
                          line.completed!
                              ? Icons.check_rounded
                              : Icons.more_horiz_rounded,
                          size: 15,
                          color: line.completed!
                              ? spec.workflowSuccess
                              : spec.workflowRunning)),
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
  bool _offscreenCollapse = false;

  @override
  void didUpdateWidget(_ProcessBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view == widget.view) return;
    _offscreenCollapse = false;
    if (oldWidget.view != ProcessView.preview ||
        widget.view != ProcessView.collapsed) {
      return;
    }
    final box = context.findRenderObject();
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null ||
        box is! RenderBox ||
        !box.hasSize ||
        position.isScrollingNotifier.value) {
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final bottom = viewport.getOffsetToReveal(box, 0).offset + box.size.height;
    if (!bottom.isFinite || bottom > position.pixels) return;
    _offscreenCollapse = true;
    final pixels = position.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_offscreenCollapse ||
          position.isScrollingNotifier.value ||
          position.pixels != pixels) {
        return;
      }
      final current = context.findRenderObject();
      if (current is! RenderBox || !current.attached || !current.hasSize) {
        return;
      }
      final delta = viewport.getOffsetToReveal(current, 0).offset +
          current.size.height -
          bottom;
      if (delta.isFinite && delta < -0.5) {
        position.jumpTo((pixels + delta)
            .clamp(position.minScrollExtent, position.maxScrollExtent));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_offscreenCollapse || MediaQuery.disableAnimationsOf(context)) {
      return widget.body;
    }
    final motion = context.appThemeSpec.core.motion;
    return AnimatedSwitcher(
      duration: motion.standard,
      switchInCurve: motion.easeOut,
      switchOutCurve: motion.easeInOut,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        children: [
          for (final old in previous)
            ExcludeSemantics(child: IgnorePointer(child: old)),
          if (current != null) current,
        ],
      ),
      transitionBuilder: (child, animation) => SizeTransition(
        sizeFactor: animation,
        axisAlignment: -1,
        child: FadeTransition(opacity: animation, child: child),
      ),
      child: KeyedSubtree(key: ValueKey(widget.view), child: widget.body),
    );
  }
}
