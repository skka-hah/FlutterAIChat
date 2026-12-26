import 'dart:async';
import 'dart:math' as math;

import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_choice_group.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'inline_chart.dart';
import 'inline_diagram.dart';

/// One immutable data block and its local, disposable input state.
class InlineView extends StatefulWidget {
  const InlineView({super.key, required this.source, required this.markdown});

  /// Complete JSON payload, also part of the owning element's identity.
  final String source;

  /// Host Markdown renderer with nested components disabled.
  final Widget Function(String) markdown;
  @override
  State<InlineView> createState() => _InlineViewState();
}

class _InlineViewState extends State<InlineView> {
  late final document = InlineDocument.parse(widget.source);
  late final values = Map.of(document!.defaults);
  final selections = <InlineNode, int>{};
  final _text = <InlineNode, Widget>{};
  String? _copied;
  Timer? _feedback;

  @override
  void dispose() {
    _feedback?.cancel();
    super.dispose();
  }

  // Resolve theme tokens inside build so changing themes keeps local choices.
  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final root = document?.root;
    if (root == null) return Text(InlineDocument.fallback(widget.source));
    final gap = spec.core.spacing;

    final content = _render(root);
    if (root.kind == InlineKind.markdown) return content;
    final result = document!.currentResult(values, selections);
    return Padding(
        padding: EdgeInsets.symmetric(vertical: gap.xs),
        child: AppSurface(
            role: AppSurfaceRole.figure,
            child: DefaultTextStyle(
              style: context.uiType(15),
              child: LayoutBuilder(
                  builder: (context, box) => Padding(
                      padding:
                          EdgeInsets.all(box.maxWidth < 320 ? gap.md : gap.lg),
                      child: result.isEmpty
                          ? content
                          : _withCopy(content, result))),
            )));
  }

  Widget _withCopy(Widget content, String result) {
    final spec = context.appThemeSpec;
    final copied = _copied == result;
    final color = copied ? spec.markdown.copySuccessAccent : spec.secondaryText;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        content,
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => _copyResult(result),
            icon: Icon(copied ? Icons.check : Icons.copy_outlined, size: 16),
            label: Text(copied ? '已复制当前结果' : '复制当前结果',
                style: context.uiType(13, color: color)),
            style: TextButton.styleFrom(
              foregroundColor: color,
              minimumSize: const Size(44, 44),
              padding: EdgeInsets.symmetric(horizontal: spec.core.spacing.xxs),
              animationDuration: context.motionDuration(spec.core.motion.quick),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _copyResult(String result) async {
    try {
      await Clipboard.setData(ClipboardData(text: result));
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('复制失败，请重试')));
      return;
    }
    if (!mounted) return;
    _feedback?.cancel();
    setState(() => _copied = result);
    _feedback = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = null);
    });
  }

  Widget _render(InlineNode node) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final accent = spec.semantic.chart.series1;
    final label = node.string('label');
    final choice = selections[node] ??
        (node.kind == InlineKind.slider && node.list('data').isNotEmpty
            ? node.initialIndex
            : 0);
    final amount = node.amount;
    Widget stack(List<Widget> children, {double? spacing}) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: spacing ?? gap.md,
          children: children,
        );
    switch (node.kind) {
      case InlineKind.markdown:
        return _text.putIfAbsent(
            node, () => widget.markdown(node.string('text')));
      case InlineKind.column:
        return stack(node.children.map(_render).toList(), spacing: gap.lg);
      case InlineKind.grid:
      case InlineKind.row:
        return _columns(
            node.children.map(_render).toList(),
            node.kind == InlineKind.row
                ? node.children.length
                : node.number('columns', 2).toInt());
      case InlineKind.group:
        return stack([
          if (node.string('title').isNotEmpty)
            Text(node.string('title'), style: context.sectionTitle),
          ...node.children.map(_render),
        ], spacing: gap.lg);
      case InlineKind.tabs:
        return stack([
          _choices(node, node.list('labels').cast<String>()),
          AnimatedSize(
              alignment: Alignment.topCenter,
              duration: context.motionDuration(spec.core.motion.quick),
              curve: spec.core.motion.easeOut,
              child: SizedBox(
                  width: double.infinity,
                  child: KeyedSubtree(
                      key: ValueKey(choice),
                      child: _render(node.children[choice])))),
        ]);
      case InlineKind.segmented:
        return stack([
          Text(label, style: context.captionStyle),
          _choices(node, [for (final p in node.data) p.$1])
        ]);
      case InlineKind.slider:
        final id = node.string('id');
        final samples = node.data;
        final discrete = samples.isNotEmpty;
        final min = discrete ? 0.0 : node.number('min');
        final max = discrete ? samples.length - 1.0 : node.number('max');
        final step = discrete ? 1.0 : node.number('step');
        final current = discrete ? choice.toDouble() : values[id]!;
        String sample(int i) => '${samples[i].$1} · ${amount(samples[i].$2)}';
        final readoutStyle =
            context.uiType(discrete ? 22 : 17, weight: FontWeight.w600);
        final display = discrete
            ? IndexedStack(index: choice, children: [
                for (var i = 0; i < samples.length; i++)
                  Text(sample(i), style: readoutStyle),
              ])
            : Text(amount(current), style: readoutStyle);
        final caption = Text(label, style: context.captionStyle);
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Reserve the tallest sample so long labels never move the thumb.
              if (discrete) ...[
                caption,
                SizedBox(height: gap.xxs),
                display
              ] else
                Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: gap.xs,
                    children: [caption, display]),
              Semantics(
                  label: label,
                  child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        tickMarkShape: discrete
                            ? const RoundSliderTickMarkShape(tickMarkRadius: 2)
                            : SliderTickMarkShape.noTickMark,
                      ),
                      child: Slider(
                        value: current,
                        min: min,
                        max: max,
                        divisions:
                            step > 0 ? ((max - min) / step).round() : null,
                        semanticFormatterCallback: (n) =>
                            discrete ? sample(n.round()) : amount(n),
                        onChanged: (next) => setState(() {
                          if (discrete) {
                            selections[node] = next.round();
                            values[id] = samples[next.round()].$2;
                          } else {
                            values[id] = next;
                          }
                        }),
                      ))),
              Padding(
                  padding: EdgeInsets.symmetric(horizontal: gap.lg),
                  child: DefaultTextStyle.merge(
                      style: context.captionStyle,
                      child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                                child: Text(discrete
                                    ? samples.first.$1
                                    : inlineNumber(min))),
                            Flexible(
                                child: Text(
                                    discrete
                                        ? samples.last.$1
                                        : inlineNumber(max),
                                    textAlign: TextAlign.end)),
                          ]))),
            ]);
      case InlineKind.metric:
        // Keep the formatted value intact for copying and assistive technology.
        final formatted = amount(node.evaluate(values));
        final suffix = node.string('unit');
        final split = formatted.endsWith(suffix)
            ? formatted.length - suffix.length
            : formatted.length;
        final number = formatted.substring(0, split).trimRight();
        final unit = formatted.substring(number.length);
        return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap.xxs,
            children: [
              Text(label, style: context.captionStyle),
              Text.rich(TextSpan(
                  text: number,
                  style: context.uiType(22, weight: FontWeight.w600),
                  children: [
                    if (unit.isNotEmpty)
                      TextSpan(
                          text: unit,
                          style: context.uiType(14,
                              color: spec.semantic.text.tertiary))
                  ])),
            ]);
      case InlineKind.progress:
        final value = node.evaluate(values);
        final ratio = value == null ? 0.0 : value / node.number('max');
        final percent = inlinePercent(value == null ? null : ratio * 100);
        return stack([
          Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: gap.xs,
              children: [
                Text(label, style: context.uiType(14, weight: FontWeight.w500)),
                Text(percent,
                    style: context.uiType(16, weight: FontWeight.w600)),
              ]),
          LinearProgressIndicator(
              value: ratio.clamp(0, 1),
              color: accent,
              minHeight: gap.xs,
              backgroundColor: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(spec.core.radius.pill)),
          Text('${amount(value)} / ${amount(node.number('max'))}',
              style: context.captionStyle),
        ], spacing: gap.xs);
      case InlineKind.timeline:
        return InlineTimeline(items: node.list('items'));
      case InlineKind.flowchart:
        return InlineFlowchart(steps: node.list('steps'));
      case InlineKind.bar:
      case InlineKind.line:
      case InlineKind.donut:
        return InlineChart(
            key: ObjectKey(node),
            node: node,
            selected: selections[node],
            onSelect: (i) => setState(() => selections[node] = i));
    }
  }

  Widget _choices(InlineNode node, List<String> labels) {
    final tabs = node.kind == InlineKind.tabs;
    return AppChoiceGroup<int>(
        value: selections[node] ?? 0,
        options: {for (final (i, label) in labels.indexed) i: label},
        tabs: tabs,
        onChanged: (i) => setState(() {
              selections[node] = i;
              if (!tabs) values[node.string('id')] = node.data[i].$2;
            }));
  }

  Widget _columns(List<Widget> children, int requested) {
    final gap = context.appThemeSpec.core.spacing;
    final minWidth = MediaQuery.textScalerOf(context).scale(116);
    final spacing = gap.sm;
    return LayoutBuilder(builder: (context, box) {
      final count = math.min(
          requested,
          math.max(
              1, ((box.maxWidth + spacing) / (minWidth + spacing)).floor()));
      final width = (box.maxWidth - spacing * (count - 1)) / count;
      return Wrap(spacing: spacing, runSpacing: gap.md, children: [
        for (final child in children) SizedBox(width: width, child: child),
      ]);
    });
  }
}
