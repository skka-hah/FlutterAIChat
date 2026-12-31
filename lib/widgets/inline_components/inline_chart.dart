import 'dart:math' as math;

import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import '../shared/app_pressable.dart';

/// A bounded series with shared labels, readouts and gesture behavior.
class InlineChart extends StatelessWidget {
  const InlineChart(
      {super.key,
      required this.node,
      required this.selected,
      required this.onSelect});

  /// Validated bar, line or donut series.
  final InlineNode node;

  /// Current point, or null to select the default.
  final int? selected;

  /// Local selection only.
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final colors = spec.semantic.chart;
    final gap = spec.core.spacing;
    final data = node.data;
    final values = data.map((p) => p.$2);
    final high = values.reduce(math.max);
    final low = values.reduce(math.min);
    final total = values.reduce((a, b) => a + b);
    final line = node.kind == InlineKind.line;
    final donut = node.kind == InlineKind.donut;
    final index = selected ??
        (line ? data.length - 1 : data.indexWhere((p) => p.$2 == high));
    final unit = node.string('unit');
    final palette = [
      colors.series1,
      colors.series2,
      colors.series3,
      colors.series5,
      colors.series4
    ];
    String amount(double n) => '${inlineNumber(n)} $unit'.trim();
    String point(int i) => '${data[i].$1} · ${amount(data[i].$2)}';
    String share(int i) => inlinePercent(data[i].$2 / total * 100);
    final title = node.string('title');
    final scale = MediaQuery.textScalerOf(context);
    final caption = context.captionStyle;
    final radius = BorderRadius.circular(spec.core.radius.sm);

    String rank(int i) {
      final value = data[i].$2;
      final place = 1 + values.where((n) => n > value).length;
      final delta = value == high ? '' : ' · 比最高值少 ${amount(high - value)}';
      return '${data[i].$1} · 第 $place 名$delta';
    }

    Widget readout(String Function(int) label, TextStyle style) =>
        IndexedStack(index: index, children: [
          for (var i = 0; i < data.length; i++) Text(label(i), style: style),
        ]);

    Widget trend() => Semantics(
          value: point(index),
          increasedValue: index + 1 < data.length ? point(index + 1) : null,
          decreasedValue: index > 0 ? point(index - 1) : null,
          onIncrease:
              index + 1 < data.length ? () => onSelect(index + 1) : null,
          onDecrease: index > 0 ? () => onSelect(index - 1) : null,
          child: Padding(
              padding: EdgeInsets.all(gap.xs),
              child: LayoutBuilder(builder: (context, box) {
                void pick(double x) {
                  final next =
                      ((data.length - 1) * (x / box.maxWidth).clamp(0, 1))
                          .round();
                  if (next != index) onSelect(next);
                }

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => pick(d.localPosition.dx),
                  onHorizontalDragStart: (d) => pick(d.localPosition.dx),
                  onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
                  child: CustomPaint(
                      size: Size(box.maxWidth, 126),
                      painter: _TrendPainter(data, index, colors, spec.paper)),
                );
              })),
        );
    Widget bar(double value, bool active) {
      final start = math.min(0.0, low);
      final range = math.max(0.0, high) - start;
      final zero = range == 0 ? 0.0 : -start / range;
      final end = range == 0 ? 0.0 : (value - start) / range;
      return ClipRRect(
        borderRadius: BorderRadius.circular(spec.core.radius.sm / 2),
        child: LayoutBuilder(
            builder: (context, box) => SizedBox(
                height: gap.md,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                        left: box.maxWidth * math.min(zero, end),
                        width: box.maxWidth * (zero - end).abs(),
                        top: 0,
                        bottom: 0,
                        child: AnimatedContainer(
                          duration:
                              context.motionDuration(spec.core.motion.quick),
                          curve: spec.core.motion.easeOut,
                          decoration: BoxDecoration(
                            color: active
                                ? colors.series1
                                : colors.series1.withValues(alpha: 0.35),
                            borderRadius:
                                BorderRadius.circular(spec.core.radius.sm / 2),
                          ),
                        )),
                    if (low < 0 && high > 0)
                      Positioned(
                          left: box.maxWidth * zero,
                          top: 0,
                          bottom: 0,
                          width: 1,
                          child: ColoredBox(color: colors.axis)),
                  ],
                ))),
      );
    }

    Widget selectable(int i, Widget child) => Semantics(
        button: true,
        selected: i == index,
        child: AppPressable(
            borderRadius: radius,
            tintColor: colors.series1,
            onTap: () => onSelect(i),
            child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                    padding: EdgeInsets.symmetric(vertical: gap.xxs),
                    child: Align(
                        alignment: Alignment.centerLeft, child: child)))));

    Widget barRow(int i, bool compact) {
      final active = i == index;
      final style = context.uiType(14,
          weight: active ? FontWeight.w600 : FontWeight.w400);
      final name = Text(data[i].$1, style: style);
      final amountText =
          Text(amount(data[i].$2), style: style, textAlign: TextAlign.right);
      final track = bar(data[i].$2, active);
      return selectable(
          i,
          compact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: gap.xxs,
                  children: [
                      Row(children: [
                        Expanded(child: name),
                        Expanded(child: amountText)
                      ]),
                      track
                    ])
              : Row(children: [
                  SizedBox(width: scale.scale(54), child: name),
                  Expanded(child: track),
                  SizedBox(width: scale.scale(76), child: amountText)
                ]));
    }

    Widget legend(int i, bool compact) {
      final active = i == index;
      final style = context.uiType(14,
          weight: active ? FontWeight.w600 : FontWeight.w400);
      final number =
          Text(amount(data[i].$2), style: style, textAlign: TextAlign.end);
      final percent = Text(share(i), style: caption, textAlign: TextAlign.end);
      return selectable(
          i,
          AnimatedContainer(
              duration: context.motionDuration(spec.core.motion.quick),
              curve: spec.core.motion.easeOut,
              padding: EdgeInsets.all(gap.xs),
              decoration: BoxDecoration(
                  borderRadius: radius,
                  color: palette[i].withValues(alpha: active ? .09 : 0)),
              child: Row(children: [
                Container(
                    width: gap.sm,
                    height: gap.sm,
                    decoration: BoxDecoration(
                        color: palette[i],
                        borderRadius:
                            BorderRadius.circular(spec.core.radius.sm / 2))),
                SizedBox(width: gap.xs),
                Expanded(child: Text(data[i].$1, style: style)),
                if (compact)
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [number, percent]))
                else ...[
                  Expanded(child: number),
                  SizedBox(width: scale.scale(65), child: percent)
                ],
              ])));
    }

    Widget axis() {
      final all = data.length <= 7 && data.every((p) => p.$1.length <= 3);
      return LayoutBuilder(builder: (context, box) {
        final full = all && box.maxWidth >= scale.scale(data.length * 41);
        if (!full) {
          return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(data.first.$1, style: caption)),
                Flexible(
                    child: Text(data.last.$1,
                        style: caption, textAlign: TextAlign.right)),
              ]);
        }
        return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final (i, p) in data.indexed)
                Flexible(
                    child: Text(p.$1,
                        style: i == index
                            ? caption.copyWith(
                                color: spec.primaryText,
                                fontWeight: FontWeight.w600)
                            : caption)),
            ]);
      });
    }

    if (line) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: gap.xs,
            runSpacing: gap.xxs,
            children: [
              if (title.isNotEmpty) Text(title, style: context.sectionTitle),
              readout(
                  point,
                  context.uiType(14,
                      color: colors.series2, weight: FontWeight.w600)),
            ]),
        SizedBox(height: gap.md),
        trend(),
        SizedBox(height: gap.xxs),
        axis(),
      ]);
    }

    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < scale.scale(260);
      final showStacked = compact ||
          data.any((p) => p.$1.length > 3 || amount(p.$2).length > 8);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title.isNotEmpty) ...[
          Text(title, style: context.sectionTitle),
          SizedBox(height: gap.sm)
        ],
        if (donut) ...[
          Center(
              child: SizedBox.square(
                  dimension: math.min(box.maxWidth, 170),
                  child: CustomPaint(
                      painter: _RingPainter(
                          [for (final n in values) n / total], palette, index),
                      child: Center(
                          child: FractionallySizedBox(
                              widthFactor: .58,
                              heightFactor: .52,
                              child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(share(index),
                                      style: context.uiType(28,
                                          weight: FontWeight.w600)))))))),
          SizedBox(height: gap.sm),
          for (var i = 0; i < data.length; i++) legend(i, compact),
        ] else ...[
          for (var i = 0; i < data.length; i++) barRow(i, showStacked),
          SizedBox(height: gap.xs),
          Row(children: [
            Icon(Icons.leaderboard_outlined, size: 16, color: colors.series1),
            SizedBox(width: gap.xs),
            Expanded(
                child: readout(
                    rank, context.uiType(13, color: spec.secondaryText))),
          ]),
        ]
      ]);
    });
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.fractions, this.palette, this.selected);
  final List<double> fractions;
  final List<Color> palette;
  final int selected;
  @override
  void paint(Canvas canvas, Size size) {
    final diameter = size.shortestSide;
    final circle = Rect.fromCircle(
        center: size.center(Offset.zero), radius: diameter * .4);
    final paint = Paint()..style = PaintingStyle.stroke;
    double start = -math.pi / 2;
    for (final (i, fraction) in fractions.indexed) {
      final sweep = fraction * 2 * math.pi;
      final gap = fraction == 1 ? 0.0 : math.min(sweep * .12, .035);
      paint.color = palette[i];
      paint.strokeWidth = diameter * (i == selected ? .155 : .105);
      canvas.drawArc(circle, start + gap / 2, sweep - gap, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.selected != selected ||
      oldDelegate.palette != palette ||
      oldDelegate.fractions != fractions;
}

class _TrendPainter extends CustomPainter {
  const _TrendPainter(this.samples, this.index, this.colors, this.paper);
  final Color paper;
  final List<(String, double)> samples;
  final int index;
  final AppChartSemanticTokens colors;

  @override
  void paint(Canvas canvas, Size size) {
    final values = samples.map((s) => s.$2);
    final low = values.reduce(math.min);
    final high = values.reduce(math.max);
    double y(num value) => low == high
        ? size.height / 2
        : size.height * ((high - value) / (high - low));
    final points = [
      for (final (i, sample) in samples.indexed)
        Offset(size.width * i / (samples.length - 1), y(sample.$2))
    ];
    final paint = Paint()
      ..color = colors.grid
      ..strokeWidth = 1;
    for (final dy in [0.0, size.height / 2, size.height]) {
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), paint);
    }
    final zero = y(0.0.clamp(low, high));
    if (low < 0 && high > 0) {
      canvas.drawLine(Offset(0, zero), Offset(size.width, zero),
          paint..color = colors.axis);
    }
    final selected = points[index];
    final path = Path()..addPolygon(points, false);
    canvas.drawPath(
        Path.from(path)
          ..lineTo(size.width, zero)
          ..lineTo(0, zero)
          ..close(),
        paint..color = colors.series2.withValues(alpha: .075));
    canvas.drawLine(Offset(selected.dx, 0), Offset(selected.dx, size.height),
        paint..color = colors.series2.withValues(alpha: .42));
    canvas.drawPath(
        path,
        paint
          ..color = colors.series2
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
    paint.style = PaintingStyle.fill;
    if (samples.length <= 12) {
      for (final point in points) {
        canvas.drawCircle(point, 2.6, paint);
      }
    }
    canvas.drawCircle(selected, 6, paint..color = paper);
    canvas.drawCircle(selected, 4.5, paint..color = colors.series2);
  }

  @override
  bool shouldRepaint(_TrendPainter oldDelegate) =>
      oldDelegate.index != index ||
      oldDelegate.colors != colors ||
      oldDelegate.paper != paper ||
      oldDelegate.samples != samples;
}
