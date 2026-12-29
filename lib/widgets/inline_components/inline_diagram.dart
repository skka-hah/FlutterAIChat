import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';

/// A continuous rail follows the natural height of each event description.
class InlineTimeline extends StatelessWidget {
  const InlineTimeline({super.key, required this.items});

  /// Ordered pairs of time and description.
  final List<dynamic> items;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final accent = spec.semantic.chart.series1;
    final mid = MediaQuery.textScalerOf(context).scale(15) * .7;
    final dot = gap.sm;
    final width = spec.core.stroke.medium;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, item) in items.indexed)
        Stack(children: [
          if (items.length > 1)
            Positioned(
                left: (dot - width) / 2,
                top: i == 0 ? mid : 0,
                bottom: i == items.length - 1 ? null : 0,
                height: i == items.length - 1 ? mid : null,
                width: width,
                child: ColoredBox(color: spec.semantic.interaction.border)),
          Positioned(
              left: 0,
              top: mid - dot / 2,
              child: Container(
                  width: dot,
                  height: dot,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i == 0 ? accent : spec.paper,
                      border: Border.all(
                          color: accent, width: spec.core.stroke.strong)))),
          Padding(
              padding: EdgeInsets.only(
                  left: dot + gap.md,
                  bottom: i == items.length - 1 ? 0 : gap.xl),
              child: LayoutBuilder(builder: (context, box) {
                final label = item[0] as String;
                final time = Text(label,
                    style: context.uiType(15, weight: FontWeight.w600));
                final description = Text(item[1] as String);
                final scale = MediaQuery.textScalerOf(context);
                if (box.maxWidth < scale.scale(230) || label.length > 6) {
                  return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap.xxs,
                      children: [time, description]);
                }
                return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: scale.scale(68), child: time),
                      Expanded(child: description),
                    ]);
              })),
        ])
    ]);
  }
}

/// Ordered stages with connected, equal-height branches for parallel work.
class InlineFlowchart extends StatelessWidget {
  const InlineFlowchart({super.key, required this.steps});

  /// Each stage is a label or a list of simultaneous actions.
  final List<dynamic> steps;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = spec.core.radius;
    final groups = [
      for (final step in steps)
        step is List ? step.cast<String>() : [step as String]
    ];
    return LayoutBuilder(builder: (context, box) {
      final narrow = MediaQuery.textScalerOf(context).scale(88);
      bool stacked(List<String> stage) =>
          stage.length > 1 && box.maxWidth / stage.length < narrow;
      int lanes(List<String> stage) => stacked(stage) ? 1 : stage.length;
      Widget label(String text, Color tint) => Container(
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(vertical: gap.sm, horizontal: gap.xs),
          decoration: BoxDecoration(
              color: Color.alphaBlend(tint.withValues(alpha: .09), spec.paper),
              borderRadius: BorderRadius.circular(radius.sm),
              border: Border.all(color: tint.withValues(alpha: .26))),
          child: Text(text,
              style: context.uiType(14, weight: FontWeight.w500),
              textAlign: TextAlign.center));
      Widget stage(List<String> parts, int index) {
        final colors = spec.semantic.chart;
        if (parts.length == 1) {
          return FractionallySizedBox(
              widthFactor: box.maxWidth < narrow * 2 ? 1 : .76,
              child: label(
                  parts.first,
                  index == groups.length - 1
                      ? colors.series2
                      : index == 0
                          ? colors.series1
                          : spec.semantic.text.tertiary));
        }
        final palette = [colors.series1, colors.series2, colors.series3];
        final branches = [
          for (final (i, text) in parts.indexed) label(text, palette[i])
        ];
        if (stacked(parts)) {
          return Column(spacing: gap.xxs, children: [
            Text('同时进行', style: context.captionStyle),
            ...branches
          ]);
        }
        return IntrinsicHeight(
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final child in branches)
            Expanded(
                child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: gap.xxs),
                    child: child)),
        ]));
      }

      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, parts) in groups.indexed) ...[
          if (i > 0)
            SizedBox(
                height: gap.lg * 2,
                child: CustomPaint(
                    painter: _Connector(lanes(groups[i - 1]), lanes(parts),
                        spec.semantic.text.tertiary, spec.core.stroke.medium))),
          stage(parts, i),
        ]
      ]);
    });
  }
}

class _Connector extends CustomPainter {
  const _Connector(this.from, this.to, this.color, this.stroke);
  final int from, to;
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final h = size.height;
    final x = size.width / 2;
    final path = Path();
    // Two junctions keep consecutive parallel stages from looking one-to-one.
    void join(int count, bool down) {
      final y = h * (from > 1 && to > 1 ? (down ? .65 : .35) : .5);
      final end = down ? h - stroke : 0.0;
      for (var i = 0; i < count; i++) {
        final center = size.width * (i + .5) / count;
        path
          ..moveTo(x, y)
          ..lineTo(center, y)
          ..lineTo(center, end);
        if (down) {
          path
            ..moveTo(center - h * .11, end - h * .12)
            ..lineTo(center, end)
            ..lineTo(center + h * .11, end - h * .12);
        }
      }
    }

    join(from, false);
    join(to, true);
    if (from > 1 && to > 1) {
      path
        ..moveTo(x, h * .35)
        ..lineTo(x, h * .65);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_Connector old) =>
      from != old.from ||
      to != old.to ||
      color != old.color ||
      stroke != old.stroke;
}
