import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../runtime/evaluator.dart';
import '../theme/answer_ui_theme.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

/// Builds the Layer A chart and diagram renderers for `packages/answer_ui`.
///
/// Covers `BarChart`, `LineChart`, `DonutChart`, `Timeline`, and `Flowchart`.
/// Interactive selections are persisted via [AnswerUiSession.readLocal] and
/// [AnswerUiSession.writeLocal] keyed by `element.path` so user state survives
/// streaming updates and final answer takeover.
Map<String, AnswerUiNodeRenderer> buildChartDiagramRenderers() =>
    <String, AnswerUiNodeRenderer>{
      'BarChart': _renderBarChart,
      'LineChart': _renderLineChart,
      'DonutChart': _renderDonutChart,
      'Timeline': _renderTimeline,
      'Flowchart': _renderFlowchart,
    };

// ── Shared Data Parsing & Formatting ─────────────────────────────────────────

typedef _SeriesPoint = ({String label, double value});
typedef _TimelineEntry = ({String time, String title, String detail});

String _readString(Map<String, Object?> props, String key) {
  final raw = props[key];
  if (raw == null) return '';
  return raw.toString().trim();
}

double? _toFiniteDouble(Object? raw) {
  if (raw is num) {
    final d = raw.toDouble();
    return d.isFinite ? d : null;
  }
  if (raw is String) {
    final cleaned = raw.trim().replaceAll(',', '');
    final parsed = double.tryParse(cleaned);
    return parsed != null && parsed.isFinite ? parsed : null;
  }
  return null;
}

List<_SeriesPoint> _parseSeries(Object? raw) {
  if (raw is! List<Object?>) return const <_SeriesPoint>[];
  final points = <_SeriesPoint>[];
  for (final item in raw) {
    if (item is List<Object?> && item.length >= 2) {
      final label = item[0]?.toString().trim() ?? '';
      final value = _toFiniteDouble(item[1]);
      if (label.isNotEmpty && value != null) {
        points.add((label: label, value: value));
      }
    } else if (item is Map<Object?, Object?>) {
      final labelRaw = item['label'] ?? item['name'] ?? item['x'];
      final valueRaw = item['value'] ?? item['y'] ?? item['v'];
      final label = labelRaw?.toString().trim() ?? '';
      final value = _toFiniteDouble(valueRaw);
      if (label.isNotEmpty && value != null) {
        points.add((label: label, value: value));
      }
    }
  }
  return points;
}

List<_TimelineEntry> _parseTimelineItems(Object? raw) {
  if (raw is! List<Object?>) return const <_TimelineEntry>[];
  final entries = <_TimelineEntry>[];
  for (final item in raw) {
    if (item is List<Object?> && item.isNotEmpty) {
      if (item.length == 1) {
        final title = item[0]?.toString().trim() ?? '';
        if (title.isNotEmpty) {
          entries.add((time: '', title: title, detail: ''));
        }
      } else {
        final time = item[0]?.toString().trim() ?? '';
        final title = item[1]?.toString().trim() ?? '';
        final detail =
            item.length >= 3 ? (item[2]?.toString().trim() ?? '') : '';
        if (time.isNotEmpty || title.isNotEmpty || detail.isNotEmpty) {
          entries.add((
            time: title.isNotEmpty ? time : '',
            title: title.isNotEmpty ? title : time,
            detail: detail,
          ));
        }
      }
    } else if (item is Map<Object?, Object?>) {
      final time = (item['time'] ?? item['date'] ?? item['step'] ?? '')
          .toString()
          .trim();
      final title =
          (item['title'] ?? item['label'] ?? item['name'] ?? '')
              .toString()
              .trim();
      final detail =
          (item['detail'] ?? item['description'] ?? item['body'] ?? '')
              .toString()
              .trim();
      if (time.isNotEmpty || title.isNotEmpty || detail.isNotEmpty) {
        entries.add((
          time: title.isNotEmpty ? time : '',
          title: title.isNotEmpty ? title : time,
          detail: detail,
        ));
      }
    } else if (item != null) {
      final text = item.toString().trim();
      if (text.isNotEmpty) {
        entries.add((time: '', title: text, detail: ''));
      }
    }
  }
  return entries;
}

List<List<String>> _parseFlowSteps(Object? raw) {
  if (raw is! List<Object?>) return const <List<String>>[];
  final groups = <List<String>>[];
  for (final step in raw) {
    if (step is List<Object?>) {
      // Support both parallel stage `["A", "B"]` and nested `[stageTitle, ["A", "B"]]`.
      final hasNestedList = step.any((item) => item is List<Object?>);
      if (hasNestedList) {
        for (final part in step) {
          if (part is List<Object?>) {
            final nestedBranches = <String>[];
            for (final branch in part) {
              final label = branch?.toString().trim() ?? '';
              if (label.isNotEmpty) nestedBranches.add(label);
            }
            if (nestedBranches.isNotEmpty) {
              groups.add(nestedBranches);
            }
          } else if (part != null) {
            final label = part.toString().trim();
            if (label.isNotEmpty) groups.add(<String>[label]);
          }
        }
      } else {
        final branches = <String>[];
        for (final branch in step) {
          final label = branch?.toString().trim() ?? '';
          if (label.isNotEmpty) {
            branches.add(label);
          }
        }
        if (branches.isNotEmpty) {
          groups.add(branches);
        }
      }
    } else if (step != null) {
      final label = step.toString().trim();
      if (label.isNotEmpty) {
        groups.add(<String>[label]);
      }
    }
  }
  return groups;
}

Color _seriesColor(AnswerUiThemeData theme, int index) {
  if (theme.chartPalette.isEmpty) return theme.accent;
  return theme.chartPalette[index % theme.chartPalette.length];
}

int _resolveSelectedIndex(
  AnswerUiRenderContext ctx,
  String path,
  int length,
  int defaultIndex,
) {
  final saved = ctx.session.readLocal<int>(path);
  if (saved != null && saved >= 0 && saved < length) {
    return saved;
  }
  return defaultIndex.clamp(0, length - 1);
}

String _formatPercent(double ratio) {
  final pct = ratio * 100;
  if (!pct.isFinite || pct <= 0) return '0%';
  if (pct < 0.1) return '<0.1%';
  if ((pct - pct.roundToDouble()).abs() < 0.05) {
    return '${pct.round()}%';
  }
  return '${pct.toStringAsFixed(1)}%';
}

/// Soft borderless warm canvas for standalone charts; drops outer padding and
/// background automatically when already hosted inside a Card/Box surface.
class _ChartCanvasBox extends StatelessWidget {
  const _ChartCanvasBox({required this.theme, required this.child});

  final AnswerUiThemeData theme;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final inCard = UiSurfaceScope.isInsideCard(context);
    return UiSurfaceBox(
      surface: inCard ? 'plain' : 'subtle',
      padding: inCard ? EdgeInsets.zero : EdgeInsets.all(theme.spacingLg),
      child: child,
    );
  }
}

Widget _buildEmptyChartState(
  AnswerUiThemeData theme, {
  required String title,
  required String message,
  required IconData icon,
}) {
  return _ChartCanvasBox(
    theme: theme,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title.isNotEmpty) ...[
          Text(title, style: theme.uiStyle(15, weight: FontWeight.w600)),
          SizedBox(height: theme.spacingSm),
        ],
        Row(
          children: [
            Icon(icon, size: 18, color: theme.textTertiary),
            SizedBox(width: theme.spacingSm),
            Expanded(
              child: Text(
                message,
                style: theme.uiStyle(13, color: theme.textSecondary),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

// ── 1. BarChart ──────────────────────────────────────────────────────────────

Widget _renderBarChart(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _readString(element.props, 'title');
  final unit = _readString(element.props, 'unit');
  final data = _parseSeries(element.props['data']);

  if (data.isEmpty) {
    return _buildEmptyChartState(
      theme,
      title: title,
      message: theme.strings.emptyBarChart,
      icon: Icons.bar_chart_rounded,
    );
  }

  final values = [for (final p in data) p.value];
  final high = values.reduce(math.max);
  final low = values.reduce(math.min);
  final defaultIndex = data.indexWhere((p) => p.value == high);
  final selectedIndex = _resolveSelectedIndex(
    ctx,
    element.path,
    data.length,
    defaultIndex < 0 ? 0 : defaultIndex,
  );
  final accentColor = _seriesColor(theme, 0);
  final isDark = theme.brightness == Brightness.dark;
  final scale = MediaQuery.textScalerOf(context);
  final motion = theme.motion(context, theme.motionQuick);
  final rowRadius = BorderRadius.circular(theme.radiusSm);

  final startBound = math.min(0.0, low);
  final endBound = math.max(0.0, high);
  final range = endBound - startBound;
  final zeroFrac = range == 0 ? 0.0 : -startBound / range;
  final showZeroAxis = low < 0;

  String amountText(double v) => formatUiValue(v, unit: unit);

  String insightFor(int i) {
    final point = data[i];
    final place = 1 + values.where((v) => v > point.value).length;
    if (point.value == high) {
      return theme.strings.barInsightHighest(point.label, place);
    }
    return theme.strings.barInsightBehind(
      point.label,
      place,
      amountText(high - point.value),
    );
  }

  Widget buildBarTrack(double value, bool active, {required bool inCard}) {
    final valFrac = range == 0 ? 0.0 : (value - startBound) / range;
    final barColor = value < 0 ? theme.danger : accentColor;
    final fillColor = active
        ? barColor
        : barColor.withValues(alpha: isDark ? 0.42 : 0.34);

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth;
          final left = width * math.min(zeroFrac, valFrac);
          final maxAvail = math.max(0.0, width - left);
          final rawWidth = width * (valFrac - zeroFrac).abs();
          final double barWidth = value == 0
              ? 0.0
              : rawWidth.clamp(math.min(3.0, maxAvail), maxAvail).toDouble();

          return SizedBox(
            height: 10,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: inCard ? theme.surfaceSubtle : theme.surfaceMuted,
                ),
                if (barWidth > 0)
                  Positioned(
                    left: left,
                    width: barWidth,
                    top: 0,
                    bottom: 0,
                    child: AnimatedContainer(
                      duration: motion,
                      curve: Curves.easeOut,
                      decoration: BoxDecoration(
                        color: fillColor,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                if (showZeroAxis)
                  Positioned(
                    left: (width * zeroFrac)
                        .clamp(0.0, math.max(0.0, width - 1.5))
                        .toDouble(),
                    top: 0,
                    bottom: 0,
                    width: 1.5,
                    child: ColoredBox(
                      color: theme.chartAxis.withValues(alpha: 0.7),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget buildBarRow(int i, bool stacked, {required bool inCard}) {
    final point = data[i];
    final active = i == selectedIndex;
    final formattedValue = amountText(point.value);
    final labelStyle = theme.uiStyle(
      14,
      weight: active ? FontWeight.w600 : FontWeight.w400,
      color: active ? theme.textPrimary : theme.textSecondary,
    );
    final valueStyle = theme.uiStyle(
      14,
      weight: active ? FontWeight.w600 : FontWeight.w500,
      color: active ? theme.textPrimary : theme.textSecondary,
      tabular: true,
    );

    final rowContent = stacked
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    flex: 3,
                    child: Text(point.label, style: labelStyle),
                  ),
                  SizedBox(width: theme.spacingSm),
                  Flexible(
                    flex: 2,
                    child: Text(
                      formattedValue,
                      style: valueStyle,
                      textAlign: TextAlign.end,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              buildBarTrack(point.value, active, inCard: inCard),
            ],
          )
        : Row(
            children: [
              SizedBox(
                width: scale.scale(72),
                child: Text(
                  point.label,
                  style: labelStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(width: theme.spacingSm),
              Expanded(child: buildBarTrack(point.value, active, inCard: inCard)),
              SizedBox(width: theme.spacingSm),
              SizedBox(
                width: scale.scale(84),
                child: Text(
                  formattedValue,
                  style: valueStyle,
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          );

    return UiPressable(
      borderRadius: rowRadius,
      tintColor: point.value < 0 ? theme.danger : accentColor,
      selected: active,
      semanticLabel: '${point.label}，$formattedValue',
      onTap: () => ctx.session.writeLocal(element.path, i),
      child: AnimatedContainer(
        duration: motion,
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 44),
        padding: EdgeInsets.symmetric(
          horizontal: theme.spacingSm,
          vertical: theme.spacingXs + 2,
        ),
        decoration: BoxDecoration(
          borderRadius: rowRadius,
          color: active
              ? (point.value < 0 ? theme.danger : accentColor)
                  .withValues(alpha: isDark ? 0.14 : 0.07)
              : Colors.transparent,
        ),
        alignment: Alignment.centerLeft,
        child: rowContent,
      ),
    );
  }

  return _ChartCanvasBox(
    theme: theme,
    child: LayoutBuilder(
      builder: (context, box) {
        final inCard = UiSurfaceScope.isInsideCard(context);
        final compact = box.maxWidth < scale.scale(300);
        final stacked = compact ||
            data.any(
              (p) => p.label.length > 5 || amountText(p.value).length > 8,
            );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty) ...[
              Text(title, style: theme.uiStyle(15, weight: FontWeight.w600)),
              SizedBox(height: theme.spacingSm),
            ],
            for (var i = 0; i < data.length; i++)
              buildBarRow(i, stacked, inCard: inCard),
            SizedBox(height: theme.spacingSm),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingSm + 2,
                vertical: theme.spacingSm,
              ),
              decoration: BoxDecoration(
                color: inCard ? theme.surfaceSubtle : theme.paper,
                borderRadius: BorderRadius.circular(theme.radiusSm),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.leaderboard_outlined,
                    size: 15,
                    color: accentColor,
                  ),
                  SizedBox(width: theme.spacingSm),
                  Expanded(
                    child: IndexedStack(
                      index: selectedIndex,
                      children: [
                        for (var i = 0; i < data.length; i++)
                          Text(
                            insightFor(i),
                            style: theme.uiStyle(
                              13,
                              color: theme.textSecondary,
                              tabular: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

// ── 2. LineChart ─────────────────────────────────────────────────────────────

Widget _renderLineChart(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _readString(element.props, 'title');
  final unit = _readString(element.props, 'unit');
  final baseline = _toFiniteDouble(element.props['baseline']);
  final data = _parseSeries(element.props['data']);

  if (data.isEmpty) {
    return _buildEmptyChartState(
      theme,
      title: title,
      message: theme.strings.emptyLineChart,
      icon: Icons.show_chart_rounded,
    );
  }

  final selectedIndex = _resolveSelectedIndex(
    ctx,
    element.path,
    data.length,
    data.length - 1,
  );
  final seriesColor = _seriesColor(theme, 1);
  final isDark = theme.brightness == Brightness.dark;
  final scale = MediaQuery.textScalerOf(context);
  final captionStyle = theme.uiStyle(
    12,
    color: theme.textTertiary,
    tabular: true,
  );

  String amountText(double v) => formatUiValue(v, unit: unit);
  String pointLabel(int i) => '${data[i].label} · ${amountText(data[i].value)}';
  final baselineLabel = baseline != null
      ? '${theme.strings.baselinePrefix}${amountText(baseline)}'
      : null;

  const horizontalPad = 10.0;

  Widget buildAxisLabels() {
    final allShort =
        data.length <= 7 && data.every((p) => p.label.length <= 5);
    return LayoutBuilder(
      builder: (context, box) {
        if (data.length == 1) {
          return Center(
            child: Text(
              data.first.label,
              style: captionStyle.copyWith(
                color: theme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
        }

        final showAll = allShort && box.maxWidth >= scale.scale(data.length * 42);
        if (showAll) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i < data.length; i++)
                Flexible(
                  child: Text(
                    data[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: i == selectedIndex
                        ? captionStyle.copyWith(
                            color: theme.textPrimary,
                            fontWeight: FontWeight.w600,
                          )
                        : captionStyle,
                  ),
                ),
            ],
          );
        }

        if (data.length >= 3) {
          final midIndex = data.length ~/ 2;
          return Row(
            children: [
              Expanded(
                child: Text(
                  data.first.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: selectedIndex == 0
                      ? captionStyle.copyWith(
                          color: theme.textPrimary,
                          fontWeight: FontWeight.w600,
                        )
                      : captionStyle,
                ),
              ),
              Expanded(
                child: Text(
                  data[midIndex].label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: selectedIndex == midIndex
                      ? captionStyle.copyWith(
                          color: theme.textPrimary,
                          fontWeight: FontWeight.w600,
                        )
                      : captionStyle,
                ),
              ),
              Expanded(
                child: Text(
                  data.last.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: selectedIndex == data.length - 1
                      ? captionStyle.copyWith(
                          color: theme.textPrimary,
                          fontWeight: FontWeight.w600,
                        )
                      : captionStyle,
                ),
              ),
            ],
          );
        }

        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                data.first.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: captionStyle,
              ),
            ),
            SizedBox(width: theme.spacingSm),
            Flexible(
              child: Text(
                data.last.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: captionStyle,
              ),
            ),
          ],
        );
      },
    );
  }

  return _ChartCanvasBox(
    theme: theme,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: theme.spacingSm,
          runSpacing: theme.spacingXs,
          children: [
            if (title.isNotEmpty)
              Text(title, style: theme.uiStyle(15, weight: FontWeight.w600)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingSm,
                vertical: 3,
              ),
              decoration: BoxDecoration(
                color: seriesColor.withValues(alpha: isDark ? 0.16 : 0.09),
                borderRadius: BorderRadius.circular(theme.radiusSm),
              ),
              child: IndexedStack(
                index: selectedIndex,
                alignment: AlignmentDirectional.centerEnd,
                children: [
                  for (var i = 0; i < data.length; i++)
                    Text(
                      pointLabel(i),
                      style: theme.uiStyle(
                        13,
                        color: seriesColor,
                        weight: FontWeight.w600,
                        tabular: true,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: theme.spacingMd),
        Semantics(
          label: title.isNotEmpty
              ? title
              : theme.strings.lineChartSemanticFallback,
          value: pointLabel(selectedIndex),
          increasedValue: selectedIndex + 1 < data.length
              ? pointLabel(selectedIndex + 1)
              : null,
          decreasedValue:
              selectedIndex > 0 ? pointLabel(selectedIndex - 1) : null,
          onIncrease: selectedIndex + 1 < data.length
              ? () => ctx.session.writeLocal(element.path, selectedIndex + 1)
              : null,
          onDecrease: selectedIndex > 0
              ? () => ctx.session.writeLocal(element.path, selectedIndex - 1)
              : null,
          child: LayoutBuilder(
            builder: (context, box) {
              final chartWidth =
                  box.hasBoundedWidth && box.maxWidth.isFinite
                      ? box.maxWidth
                      : 280.0;
              void scrub(double localX) {
                if (data.length <= 1) return;
                final plotWidth = math.max(1.0, chartWidth - horizontalPad * 2);
                final frac = ((localX - horizontalPad) / plotWidth).clamp(0.0, 1.0);
                final next = ((data.length - 1) * frac).round();
                if (next != selectedIndex) {
                  ctx.session.writeLocal(element.path, next);
                }
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) => scrub(details.localPosition.dx),
                onHorizontalDragStart: (details) =>
                    scrub(details.localPosition.dx),
                onHorizontalDragUpdate: (details) =>
                    scrub(details.localPosition.dx),
                child: CustomPaint(
                  size: Size(chartWidth, 148),
                  painter: _LineChartPainter(
                    samples: data,
                    selectedIndex: selectedIndex,
                    seriesColor: seriesColor,
                    gridColor: theme.chartGrid,
                    axisColor: theme.chartAxis,
                    baselineColor: theme.warning,
                    paperColor: UiSurfaceScope.isInsideCard(context)
                        ? theme.paper
                        : theme.surfaceSubtle,
                    isDark: isDark,
                    horizontalPad: horizontalPad,
                    baseline: baseline,
                    baselineLabel: baselineLabel,
                    baselineLabelStyle: theme.uiStyle(
                      11,
                      color: theme.warning,
                      weight: FontWeight.w600,
                      tabular: true,
                      height: 1.2,
                    ),
                    textDirection: Directionality.of(context),
                  ),
                ),
              );
            },
          ),
        ),
        SizedBox(height: theme.spacingXs),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: horizontalPad),
          child: buildAxisLabels(),
        ),
      ],
    ),
  );
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.samples,
    required this.selectedIndex,
    required this.seriesColor,
    required this.gridColor,
    required this.axisColor,
    required this.baselineColor,
    required this.paperColor,
    required this.isDark,
    required this.horizontalPad,
    required this.baseline,
    required this.baselineLabel,
    required this.baselineLabelStyle,
    required this.textDirection,
  });

  final List<_SeriesPoint> samples;
  final int selectedIndex;
  final Color seriesColor;
  final Color gridColor;
  final Color axisColor;
  final Color baselineColor;
  final Color paperColor;
  final bool isDark;
  final double horizontalPad;
  final double? baseline;
  final String? baselineLabel;
  final TextStyle baselineLabelStyle;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.width <= 0 || size.height <= 0) return;

    const topPad = 14.0;
    const bottomPad = 14.0;
    final left = horizontalPad;
    final right = math.max(left + 1, size.width - horizontalPad);
    final plotWidth = right - left;
    final plotHeight = math.max(1.0, size.height - topPad - bottomPad);

    var low = samples.first.value;
    var high = samples.first.value;
    for (final s in samples) {
      if (s.value < low) low = s.value;
      if (s.value > high) high = s.value;
    }
    if (baseline != null) {
      low = math.min(low, baseline!);
      high = math.max(high, baseline!);
    }

    double yFor(double value) {
      if (low == high) return topPad + plotHeight / 2;
      final ratio = (high - value) / (high - low);
      return topPad + plotHeight * ratio;
    }

    // Subtle horizontal gridlines.
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final frac in const [0.0, 0.5, 1.0]) {
      final y = topPad + plotHeight * frac;
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
    }

    // Zero axis when data spans negative and positive values.
    final zeroY = yFor(0.0.clamp(low, high));
    if (low < 0 && high > 0) {
      canvas.drawLine(
        Offset(left, zeroY),
        Offset(right, zeroY),
        Paint()
          ..color = axisColor.withValues(alpha: 0.55)
          ..strokeWidth = 1,
      );
    }

    // Plot points.
    final points = <Offset>[
      for (var i = 0; i < samples.length; i++)
        Offset(
          samples.length == 1
              ? left + plotWidth / 2
              : left + plotWidth * i / (samples.length - 1),
          yFor(samples[i].value),
        ),
    ];

    // Translucent vertical gradient fill under curve.
    if (points.length >= 2) {
      final curvePath = Path()..addPolygon(points, false);
      final fillBottomY = low < 0 && high > 0 ? zeroY : topPad + plotHeight;
      final areaPath = Path.from(curvePath)
        ..lineTo(points.last.dx, fillBottomY)
        ..lineTo(points.first.dx, fillBottomY)
        ..close();

      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            seriesColor.withValues(alpha: isDark ? 0.24 : 0.16),
            seriesColor.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTRB(left, topPad, right, topPad + plotHeight));
      canvas.drawPath(areaPath, areaPaint);
    }

    // Optional dashed baseline reference line + readable label.
    if (baseline != null) {
      final baseY = yFor(baseline!);
      final dashPaint = Paint()
        ..color = baselineColor.withValues(alpha: isDark ? 0.8 : 0.72)
        ..strokeWidth = 1.25
        ..strokeCap = StrokeCap.round;
      const dashWidth = 5.0;
      const dashGap = 4.0;
      var x = left;
      while (x < right) {
        final nextX = math.min(x + dashWidth, right);
        canvas.drawLine(Offset(x, baseY), Offset(nextX, baseY), dashPaint);
        x += dashWidth + dashGap;
      }

      if (baselineLabel != null && baselineLabel!.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(text: baselineLabel, style: baselineLabelStyle),
          textDirection: textDirection,
          maxLines: 1,
        )..layout(maxWidth: plotWidth * 0.7);
        final labelX = right - tp.width - 4;
        final placeAbove = baseY - tp.height - 6 >= 2;
        final labelY = placeAbove ? baseY - tp.height - 4 : baseY + 4;
        final badgeRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            labelX - 4,
            labelY - 1,
            tp.width + 8,
            tp.height + 2,
          ),
          const Radius.circular(4),
        );
        canvas.drawRRect(
          badgeRect,
          Paint()..color = paperColor.withValues(alpha: 0.9),
        );
        tp.paint(canvas, Offset(labelX, labelY));
      }
    }

    // Vertical cursor hairline at active point.
    final activePoint = points[selectedIndex.clamp(0, points.length - 1)];
    canvas.drawLine(
      Offset(activePoint.dx, topPad),
      Offset(activePoint.dx, topPad + plotHeight),
      Paint()
        ..color = seriesColor.withValues(alpha: 0.42)
        ..strokeWidth = 1.2,
    );

    // Trend stroke.
    if (points.length >= 2) {
      final linePath = Path()..addPolygon(points, false);
      canvas.drawPath(
        linePath,
        Paint()
          ..color = seriesColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // Sample dots when series is sparse.
    final dotPaint = Paint()
      ..color = seriesColor
      ..style = PaintingStyle.fill;
    if (samples.length <= 14) {
      for (final point in points) {
        canvas.drawCircle(point, 2.5, dotPaint);
      }
    }

    // Highlighted active point ring.
    canvas.drawCircle(
      activePoint,
      9,
      Paint()..color = seriesColor.withValues(alpha: isDark ? 0.24 : 0.16),
    );
    canvas.drawCircle(activePoint, 5.8, Paint()..color = paperColor);
    canvas.drawCircle(activePoint, 4.0, dotPaint);
  }

  @override
  bool shouldRepaint(_LineChartPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.seriesColor != seriesColor ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.baselineColor != baselineColor ||
      oldDelegate.paperColor != paperColor ||
      oldDelegate.isDark != isDark ||
      oldDelegate.baseline != baseline ||
      oldDelegate.baselineLabel != baselineLabel ||
      !listEquals(oldDelegate.samples, samples);
}

// ── 3. DonutChart ────────────────────────────────────────────────────────────

Widget _renderDonutChart(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _readString(element.props, 'title');
  final unit = _readString(element.props, 'unit');
  final rawPoints = _parseSeries(element.props['data']);
  final data = <_SeriesPoint>[
    for (final p in rawPoints) (label: p.label, value: math.max(0.0, p.value)),
  ];
  final total = data.fold<double>(0.0, (sum, p) => sum + p.value);

  if (data.isEmpty || total <= 0) {
    return _buildEmptyChartState(
      theme,
      title: title,
      message: theme.strings.emptyDonutChart,
      icon: Icons.donut_large_rounded,
    );
  }

  final maxVal = data.map((p) => p.value).reduce(math.max);
  final defaultIndex = data.indexWhere((p) => p.value == maxVal);
  final selectedIndex = _resolveSelectedIndex(
    ctx,
    element.path,
    data.length,
    defaultIndex < 0 ? 0 : defaultIndex,
  );
  final palette = [
    for (var i = 0; i < data.length; i++) _seriesColor(theme, i),
  ];
  final fractions = [for (final p in data) p.value / total];
  final isDark = theme.brightness == Brightness.dark;
  final scale = MediaQuery.textScalerOf(context);
  final motion = theme.motion(context, theme.motionQuick);
  final rowRadius = BorderRadius.circular(theme.radiusSm);

  String amountText(double v) => formatUiValue(v, unit: unit);
  String shareText(int i) => _formatPercent(fractions[i]);

  int? hitTestSlice(Offset localPos, double diameter) {
    final center = Offset(diameter / 2, diameter / 2);
    final delta = localPos - center;
    final dist = delta.distance;
    final radius = diameter * 0.39;
    final hitTolerance = diameter * 0.14;
    if ((dist - radius).abs() > hitTolerance) return null;

    var angle = math.atan2(delta.dy, delta.dx) + math.pi / 2;
    if (angle < 0) angle += math.pi * 2;
    final targetFrac = angle / (math.pi * 2);

    var acc = 0.0;
    int? lastNonZero;
    for (var i = 0; i < fractions.length; i++) {
      if (fractions[i] <= 0) continue;
      lastNonZero = i;
      acc += fractions[i];
      if (targetFrac <= acc) {
        return i;
      }
    }
    return lastNonZero;
  }

  Widget buildLegendRow(int i, bool compact) {
    final item = data[i];
    final active = i == selectedIndex;
    final sliceColor = palette[i];
    final formattedValue = amountText(item.value);
    final formattedShare = shareText(i);

    final labelStyle = theme.uiStyle(
      14,
      weight: active ? FontWeight.w600 : FontWeight.w400,
      color: active ? theme.textPrimary : theme.textSecondary,
    );
    final valueStyle = theme.uiStyle(
      14,
      weight: active ? FontWeight.w600 : FontWeight.w500,
      color: active ? theme.textPrimary : theme.textSecondary,
      tabular: true,
    );
    final shareStyle = theme.uiStyle(
      13,
      weight: active ? FontWeight.w600 : FontWeight.w400,
      color: active ? theme.textPrimary : theme.textTertiary,
      tabular: true,
    );

    return UiPressable(
      borderRadius: rowRadius,
      tintColor: sliceColor,
      selected: active,
      semanticLabel: theme.strings.donutLegendSemantic(
        item.label,
        formattedValue,
        formattedShare,
      ),
      onTap: () => ctx.session.writeLocal(element.path, i),
      child: AnimatedContainer(
        duration: motion,
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 44),
        padding: EdgeInsets.symmetric(
          horizontal: theme.spacingSm,
          vertical: theme.spacingXs + 2,
        ),
        decoration: BoxDecoration(
          borderRadius: rowRadius,
          color: active
              ? sliceColor.withValues(alpha: isDark ? 0.16 : 0.08)
              : Colors.transparent,
          border: Border.all(
            color: active
                ? sliceColor.withValues(alpha: isDark ? 0.34 : 0.24)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: sliceColor,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            SizedBox(width: theme.spacingSm),
            Expanded(
              child: Text(item.label, style: labelStyle),
            ),
            SizedBox(width: theme.spacingSm),
            if (compact)
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(formattedValue, style: valueStyle),
                  Text(formattedShare, style: shareStyle),
                ],
              )
            else ...[
              Flexible(
                flex: 0,
                child: Text(
                  formattedValue,
                  style: valueStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(width: theme.spacingSm),
              SizedBox(
                width: scale.scale(52),
                child: Text(
                  formattedShare,
                  style: shareStyle,
                  textAlign: TextAlign.end,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  return _ChartCanvasBox(
    theme: theme,
    child: LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < scale.scale(270);
        final ringDiameter = math.min(
          box.maxWidth,
          math.max(140.0, math.min(box.maxWidth * 0.62, 184.0)),
        );
        final activeItem = data[selectedIndex];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty) ...[
              Text(title, style: theme.uiStyle(15, weight: FontWeight.w600)),
              SizedBox(height: theme.spacingMd),
            ],
            Center(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: (details) {
                  final hit = hitTestSlice(details.localPosition, ringDiameter);
                  if (hit != null) {
                    ctx.session.writeLocal(element.path, hit);
                  }
                },
                child: SizedBox.square(
                  dimension: ringDiameter,
                  child: CustomPaint(
                    painter: _DonutRingPainter(
                      fractions: fractions,
                      palette: palette,
                      selectedIndex: selectedIndex,
                      trackColor: theme.surfaceMuted,
                    ),
                    child: Center(
                      child: FractionallySizedBox(
                        widthFactor: 0.56,
                        heightFactor: 0.54,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  shareText(selectedIndex),
                                  style: theme.uiStyle(
                                    26,
                                    weight: FontWeight.w600,
                                    tabular: true,
                                    height: 1.12,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Flexible(
                              child: Text(
                                activeItem.label,
                                maxLines: scale.scale(12) > 16 ? 1 : 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: theme.uiStyle(
                                  12,
                                  color: theme.textSecondary,
                                  height: 1.25,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(height: theme.spacingMd),
            for (var i = 0; i < data.length; i++) buildLegendRow(i, compact),
          ],
        );
      },
    ),
  );
}

class _DonutRingPainter extends CustomPainter {
  const _DonutRingPainter({
    required this.fractions,
    required this.palette,
    required this.selectedIndex,
    required this.trackColor,
  });

  final List<double> fractions;
  final List<Color> palette;
  final int selectedIndex;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final diameter = size.shortestSide;
    if (diameter <= 0) return;

    final center = size.center(Offset.zero);
    final radius = diameter * 0.39;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final nonZeroCount = fractions.where((f) => f > 0).length;
    if (nonZeroCount == 0) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = diameter * 0.105
          ..color = trackColor,
      );
      return;
    }

    var start = -math.pi / 2;
    for (var i = 0; i < fractions.length; i++) {
      final fraction = fractions[i];
      final sweep = fraction * math.pi * 2;
      if (fraction <= 0) continue;

      final strokeWidth =
          diameter * (i == selectedIndex ? 0.145 : 0.102);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..color = palette[i % palette.length]
        ..strokeWidth = strokeWidth;

      if (nonZeroCount == 1) {
        paint.strokeCap = StrokeCap.butt;
        canvas.drawArc(rect, start, math.pi * 2, false, paint);
        return;
      }

      final gap = math.min(sweep * 0.16, 0.048);
      final capAngle = (strokeWidth * 0.5) / radius;
      final available = sweep - gap;

      if (available > capAngle * 2.15) {
        paint.strokeCap = StrokeCap.round;
        canvas.drawArc(
          rect,
          start + gap / 2 + capAngle,
          available - capAngle * 2,
          false,
          paint,
        );
      } else {
        paint.strokeCap = StrokeCap.butt;
        final safeSweep = math.max(0.015, available);
        canvas.drawArc(rect, start + gap / 2, safeSweep, false, paint);
      }

      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutRingPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.trackColor != trackColor ||
      !listEquals(oldDelegate.palette, palette) ||
      !listEquals(oldDelegate.fractions, fractions);
}

// ── 4. Timeline ──────────────────────────────────────────────────────────────

Widget _renderTimeline(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final entries = _parseTimelineItems(element.props['items']);

  if (entries.isEmpty) {
    return _buildEmptyChartState(
      theme,
      title: '',
      message: theme.strings.emptyTimeline,
      icon: Icons.timeline_rounded,
    );
  }

  final accent = _seriesColor(theme, 0);
  final isDark = theme.brightness == Brightness.dark;
  final scale = MediaQuery.textScalerOf(context);
  const dotSize = 10.0;
  const railWidth = 1.5;
  final dotCenterY = scale.scale(10.5);

  return Padding(
    padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < entries.length; i++)
          _buildTimelineRow(
            theme: theme,
            entry: entries[i],
            index: i,
            total: entries.length,
            accent: accent,
            isDark: isDark,
            scale: scale,
            dotSize: dotSize,
            railWidth: railWidth,
            dotCenterY: dotCenterY,
          ),
      ],
    ),
  );
}

Widget _buildTimelineRow({
  required AnswerUiThemeData theme,
  required _TimelineEntry entry,
  required int index,
  required int total,
  required Color accent,
  required bool isDark,
  required TextScaler scale,
  required double dotSize,
  required double railWidth,
  required double dotCenterY,
}) {
  final isFirst = index == 0;
  final isLast = index == total - 1;

  Widget? timeBadge;
  if (entry.time.isNotEmpty) {
    timeBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: isFirst
            ? accent.withValues(alpha: isDark ? 0.20 : 0.10)
            : theme.surfaceSubtle,
        borderRadius: BorderRadius.circular(theme.radiusSm / 2 + 2),
        border: isFirst
            ? Border.all(color: accent.withValues(alpha: isDark ? 0.36 : 0.22))
            : null,
      ),
      child: Text(
        entry.time,
        style: theme.uiStyle(
          12,
          weight: FontWeight.w600,
          color: isFirst ? accent : theme.textSecondary,
          tabular: true,
          height: 1.35,
        ),
      ),
    );
  }

  final titleWidget = Text(
    entry.title,
    style: theme.uiStyle(
      15,
      weight: FontWeight.w600,
      color: theme.textPrimary,
      height: 1.38,
    ),
  );

  final detailWidget = entry.detail.isNotEmpty
      ? Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            entry.detail,
            style: theme.uiStyle(
              14,
              color: theme.textSecondary,
              height: 1.45,
            ),
          ),
        )
      : null;

  return Stack(
    children: [
      if (total > 1)
        Positioned(
          left: (dotSize - railWidth) / 2,
          top: isFirst ? dotCenterY : 0,
          bottom: isLast ? null : 0,
          height: isLast ? dotCenterY : null,
          width: railWidth,
          child: ColoredBox(color: theme.border),
        ),
      Positioned(
        left: 0,
        top: dotCenterY - dotSize / 2,
        child: Container(
          width: dotSize,
          height: dotSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isFirst ? accent : theme.paper,
            border: Border.all(color: accent, width: 2),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.only(
          left: dotSize + theme.spacingMd,
          bottom: isLast ? 0 : theme.spacingLg,
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            if (timeBadge == null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  titleWidget,
                  if (detailWidget != null) detailWidget,
                ],
              );
            }

            final stackTime =
                box.maxWidth < scale.scale(250) || entry.time.length > 8;
            if (stackTime) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  timeBadge,
                  const SizedBox(height: 6),
                  titleWidget,
                  if (detailWidget != null) detailWidget,
                ],
              );
            }

            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(minWidth: scale.scale(68)),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: timeBadge,
                  ),
                ),
                SizedBox(width: theme.spacingSm + 2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      titleWidget,
                      if (detailWidget != null) detailWidget,
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );
}

// ── 5. Flowchart ─────────────────────────────────────────────────────────────

Widget _renderFlowchart(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final groups = _parseFlowSteps(element.props['steps']);

  if (groups.isEmpty) {
    return _buildEmptyChartState(
      theme,
      title: '',
      message: theme.strings.emptyFlowchart,
      icon: Icons.account_tree_outlined,
    );
  }

  final isDark = theme.brightness == Brightness.dark;
  final scale = MediaQuery.textScalerOf(context);
  final branchGap = theme.spacingSm;

  return Padding(
    padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
    child: LayoutBuilder(
      builder: (context, box) {
        final minBranchWidth = scale.scale(96);

        bool isStacked(List<String> stage) =>
            stage.length > 1 &&
            (box.maxWidth - branchGap * (stage.length - 1)) / stage.length <
                minBranchWidth;

        int laneCount(List<String> stage) =>
            isStacked(stage) ? 1 : stage.length;

        Widget buildNode(String text, Color? tint) {
          final Color bg = tint == null
              ? theme.surfaceSubtle
              : Color.alphaBlend(
                  tint.withValues(alpha: isDark ? 0.16 : 0.08),
                  theme.paper,
                );
          final Color borderColor = tint == null
              ? theme.border
              : tint.withValues(alpha: isDark ? 0.36 : 0.26);

          return Container(
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(
              vertical: theme.spacingSm + 2,
              horizontal: theme.spacingMd,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(theme.radiusMd),
              border: Border.all(color: borderColor),
            ),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: theme.uiStyle(
                14,
                weight: FontWeight.w500,
                color: theme.textPrimary,
                height: 1.38,
              ),
            ),
          );
        }

        Widget buildStage(List<String> parts, int index) {
          if (parts.length == 1) {
            final Color? tint = index == 0
                ? _seriesColor(theme, 0)
                : (index == groups.length - 1 && groups.length > 1
                    ? _seriesColor(theme, 1)
                    : null);
            final wideEnough = box.maxWidth >= minBranchWidth * 2;
            return Align(
              alignment: Alignment.center,
              child: FractionallySizedBox(
                widthFactor: wideEnough ? 0.78 : 1.0,
                child: buildNode(parts.first, tint),
              ),
            );
          }

          final branchWidgets = [
            for (var i = 0; i < parts.length; i++)
              buildNode(parts[i], _seriesColor(theme, i)),
          ];

          if (isStacked(parts)) {
            return Container(
              padding: EdgeInsets.all(theme.spacingSm + 2),
              decoration: BoxDecoration(
                color: theme.surfaceSubtle,
                borderRadius: BorderRadius.circular(theme.radiusMd),
                border: Border.all(color: theme.subtleBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.paper,
                        borderRadius: BorderRadius.circular(theme.radiusSm / 2 + 2),
                        border: Border.all(color: theme.subtleBorder),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.call_split_rounded,
                            size: 13,
                            color: theme.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            theme.strings.parallelStageLabel,
                            style: theme.uiStyle(
                              12,
                              weight: FontWeight.w500,
                              color: theme.textSecondary,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: theme.spacingSm),
                  for (var i = 0; i < branchWidgets.length; i++) ...[
                    if (i > 0) SizedBox(height: theme.spacingSm),
                    branchWidgets[i],
                  ],
                ],
              ),
            );
          }

          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < branchWidgets.length; i++) ...[
                  if (i > 0) SizedBox(width: branchGap),
                  Expanded(child: branchWidgets[i]),
                ],
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < groups.length; i++) ...[
              if (i > 0)
                SizedBox(
                  height: laneCount(groups[i - 1]) > 1 &&
                          laneCount(groups[i]) > 1
                      ? 34
                      : 28,
                  child: CustomPaint(
                    painter: _FlowConnectorPainter(
                      fromLanes: laneCount(groups[i - 1]),
                      toLanes: laneCount(groups[i]),
                      branchGap: branchGap,
                      color: theme.textTertiary,
                      strokeWidth: 1.5,
                    ),
                  ),
                ),
              buildStage(groups[i], i),
            ],
          ],
        );
      },
    ),
  );
}

class _FlowConnectorPainter extends CustomPainter {
  const _FlowConnectorPainter({
    required this.fromLanes,
    required this.toLanes,
    required this.branchGap,
    required this.color,
    required this.strokeWidth,
  });

  final int fromLanes;
  final int toLanes;
  final double branchGap;
  final Color color;
  final double strokeWidth;

  double _laneCenter(double totalWidth, int count, int index) {
    if (count <= 1) return totalWidth / 2;
    final laneWidth = (totalWidth - branchGap * (count - 1)) / count;
    return index * (laneWidth + branchGap) + laneWidth / 2;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final h = size.height;
    final midX = size.width / 2;
    final endY = h - strokeWidth;
    final arrowHalfW = math.min(4.2, h * 0.14);
    final arrowH = math.min(4.6, h * 0.16);
    final path = Path();

    void drawArrowHead(double cx, double tipY) {
      path
        ..moveTo(cx - arrowHalfW, tipY - arrowH)
        ..lineTo(cx, tipY)
        ..lineTo(cx + arrowHalfW, tipY - arrowH);
    }

    if (fromLanes == 1 && toLanes == 1) {
      path
        ..moveTo(midX, 0)
        ..lineTo(midX, endY);
      drawArrowHead(midX, endY);
      canvas.drawPath(path, paint);
      return;
    }

    final splitY = fromLanes > 1 && toLanes > 1 ? h * 0.34 : h * 0.48;
    final joinY = fromLanes > 1 && toLanes > 1 ? h * 0.64 : h * 0.48;

    // Upper legs from previous stage lanes to top junction.
    for (var i = 0; i < fromLanes; i++) {
      final cx = _laneCenter(size.width, fromLanes, i);
      path
        ..moveTo(cx, 0)
        ..lineTo(cx, splitY)
        ..lineTo(midX, splitY);
    }

    // Center trunk when both adjacent stages are parallel.
    if (fromLanes > 1 && toLanes > 1) {
      path
        ..moveTo(midX, splitY)
        ..lineTo(midX, joinY);
    }

    // Lower legs from bottom junction to next stage lanes with arrowheads.
    for (var i = 0; i < toLanes; i++) {
      final cx = _laneCenter(size.width, toLanes, i);
      path
        ..moveTo(midX, joinY)
        ..lineTo(cx, joinY)
        ..lineTo(cx, endY);
      drawArrowHead(cx, endY);
    }

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_FlowConnectorPainter oldDelegate) =>
      oldDelegate.fromLanes != fromLanes ||
      oldDelegate.toLanes != toLanes ||
      oldDelegate.branchGap != branchGap ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}
