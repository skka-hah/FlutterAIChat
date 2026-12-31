import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../contract/answer_ui_ports.dart';
import '../runtime/evaluator.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

/// Builds the Layer B composable primitive renderers (layout + atomic content).
Map<String, AnswerUiNodeRenderer> buildPrimitiveRenderers() =>
    <String, AnswerUiNodeRenderer>{
      // Layout primitives
      'Stack': _buildStack,
      'Row': _buildRow,
      'Grid': _buildGrid,
      'Box': _buildBox,
      'Divider': _buildDivider,
      'Spacer': _buildSpacer,
      // Atomic content primitives
      'Title': _buildTitle,
      'Text': _buildText,
      'Caption': _buildCaption,
      'Badge': _buildBadge,
      'Icon': _buildIcon,
      'Photo': _buildPhoto,
      'Sparkline': _buildSparkline,
      'Markdown': _buildMarkdown,
    };

// ── Layout Primitives ────────────────────────────────────────────────────────

Widget _buildStack(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  if (element.children.isEmpty) return const SizedBox.shrink();
  final gap = ctx.theme.spacing(_stringProp(element, 'gap') ?? 'md');
  final align = _stringProp(element, 'align') ?? 'stretch';

  final crossAxis = switch (align) {
    'start' => CrossAxisAlignment.start,
    'center' => CrossAxisAlignment.center,
    'end' => CrossAxisAlignment.end,
    _ => CrossAxisAlignment.stretch,
  };

  final rendered = element.children.map(ctx.renderNode).toList(growable: false);
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: crossAxis,
    children: _intersperse(rendered, SizedBox(height: gap), gap > 0),
  );
}

Widget _buildRow(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final nodes = element.children;
  if (nodes.isEmpty) return const SizedBox.shrink();

  final gap = ctx.theme.spacing(_stringProp(element, 'gap') ?? 'sm');
  final align = _stringProp(element, 'align') ?? 'start';

  final flexValues = nodes.map(_extractBoxFlex).toList(growable: false);
  final hasFlex = flexValues.any((f) => f != null);

  final wrapCross = switch (align) {
    'center' => WrapCrossAlignment.center,
    'end' => WrapCrossAlignment.end,
    _ => WrapCrossAlignment.start,
  };

  return LayoutBuilder(
    builder: (context, constraints) {
      final rowCross = switch (align) {
        'center' => CrossAxisAlignment.center,
        'end' => CrossAxisAlignment.end,
        'stretch' => constraints.hasBoundedHeight
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        _ => CrossAxisAlignment.start,
      };

      // Inside an unbounded horizontal parent (e.g. horizontal scroll), avoid
      // Expanded/Flexible so RenderFlex never receives infinite main-axis width.
      if (!constraints.hasBoundedWidth) {
        final rendered = nodes.map(ctx.renderNode).toList(growable: false);
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: rowCross,
          children: _intersperse(rendered, SizedBox(width: gap), gap > 0),
        );
      }

      final maxWidth = constraints.maxWidth;
      final narrow = maxWidth < 300;
      final tooManyForRow = nodes.length > 4;

      // 1. Explicit Box(flex: ...) children sit side-by-side when width permits.
      if (hasFlex && !narrow && !tooManyForRow) {
        final rowChildren = <Widget>[];
        for (var i = 0; i < nodes.length; i++) {
          if (i > 0 && gap > 0) rowChildren.add(SizedBox(width: gap));
          final node = nodes[i];
          final widget = ctx.renderNode(node);
          final flex = flexValues[i];
          if (flex != null) {
            rowChildren.add(Expanded(flex: flex, child: widget));
          } else if (_isCompactInlineNode(node)) {
            rowChildren.add(widget);
          } else {
            rowChildren.add(Flexible(child: widget));
          }
        }
        return Row(
          crossAxisAlignment: rowCross,
          children: rowChildren,
        );
      }

      // 2. Peer block items (e.g. Row([Box(...), Box(...)]) or Metrics) share
      // horizontal space evenly when there is enough room.
      if (!hasFlex &&
          !narrow &&
          nodes.length <= 3 &&
          nodes.every(_isExpandableBlockNode) &&
          maxWidth >= nodes.length * 130) {
        final rowChildren = <Widget>[];
        for (var i = 0; i < nodes.length; i++) {
          if (i > 0 && gap > 0) rowChildren.add(SizedBox(width: gap));
          rowChildren.add(Expanded(child: ctx.renderNode(nodes[i])));
        }
        return Row(
          crossAxisAlignment: rowCross,
          children: rowChildren,
        );
      }

      // 3. Common compact-prefix / suffix pair (e.g. Icon + Title, Text + Badge)
      // keeps the label wrapping beside the compact element without dropping down.
      if (!hasFlex && !narrow && nodes.length == 2) {
        final firstCompact = _isCompactInlineNode(nodes[0]);
        final secondCompact = _isCompactInlineNode(nodes[1]);
        if (firstCompact != secondCompact) {
          final firstWidget = ctx.renderNode(nodes[0]);
          final secondWidget = ctx.renderNode(nodes[1]);
          return Row(
            crossAxisAlignment: rowCross,
            children: [
              firstCompact ? Flexible(flex: 0, child: firstWidget) : Flexible(child: firstWidget),
              if (gap > 0) SizedBox(width: gap),
              secondCompact ? Flexible(flex: 0, child: secondWidget) : Flexible(child: secondWidget),
            ],
          );
        }
      }

      // 4. Default responsive Wrap for narrow screens, chip/badge groups, or
      // rows with many children so nothing overflows horizontally.
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        crossAxisAlignment: wrapCross,
        children: nodes.map(ctx.renderNode).toList(growable: false),
      );
    },
  );
}

Widget _buildGrid(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final nodes = element.children;
  if (nodes.isEmpty) return const SizedBox.shrink();

  final requestedColumns =
      (_numProp(element, 'columns')?.round() ?? 2).clamp(1, 4);
  final gap = ctx.theme.spacing(_stringProp(element, 'gap') ?? 'sm');

  return LayoutBuilder(
    builder: (context, constraints) {
      if (!constraints.hasBoundedWidth || constraints.maxWidth <= 0) {
        final rendered = nodes.map(ctx.renderNode).toList(growable: false);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _intersperse(rendered, SizedBox(height: gap), gap > 0),
        );
      }

      final maxWidth = constraints.maxWidth;
      final minColumnWidth = MediaQuery.textScalerOf(context).scale(136);
      final fittingColumns =
          ((maxWidth + gap) / (minColumnWidth + gap)).floor().clamp(1, 4);
      final effectiveColumns = math.min(requestedColumns, fittingColumns);

      // Subtract a tiny epsilon so floating-point rounding never causes Wrap
      // to push the last column onto the next line.
      final rawItemWidth =
          (maxWidth - gap * (effectiveColumns - 1)) / effectiveColumns;
      final itemWidth = math.max(0.0, rawItemWidth - 0.05);

      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final node in nodes)
            SizedBox(
              width: itemWidth,
              child: ctx.renderNode(node),
            ),
        ],
      );
    },
  );
}

Widget _buildBox(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final surface = _stringProp(element, 'surface') ?? 'subtle';
  final tone = _stringProp(element, 'tone') ?? 'default';
  final padding = EdgeInsets.all(
    ctx.theme.spacing(_stringProp(element, 'padding') ?? 'md'),
  );
  final gap = ctx.theme.spacing(_stringProp(element, 'gap') ?? 'sm');
  final radius = BorderRadius.circular(
    ctx.theme.radius(_stringProp(element, 'radius') ?? 'md'),
  );

  final Widget inner;
  if (element.children.isEmpty) {
    inner = const SizedBox.shrink();
  } else {
    final rendered =
        element.children.map(ctx.renderNode).toList(growable: false);
    inner = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _intersperse(rendered, SizedBox(height: gap), gap > 0),
    );
  }

  return UiSurfaceBox(
    surface: surface,
    tone: tone,
    padding: padding,
    borderRadius: radius,
    child: inner,
  );
}

Widget _buildDivider(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  return Padding(
    padding: EdgeInsets.symmetric(vertical: ctx.theme.spacingXs),
    child: Divider(
      height: 1,
      thickness: 1,
      color: ctx.theme.subtleBorder,
    ),
  );
}

Widget _buildSpacer(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final size = _stringProp(element, 'size') ?? 'sm';
  return SizedBox(height: ctx.theme.spacing(size));
}

// ── Atomic Content Primitives ────────────────────────────────────────────────

Widget _buildTitle(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final text = _stringProp(element, 'text') ?? '';
  if (text.isEmpty) return const SizedBox.shrink();

  final level = (_numProp(element, 'level')?.round() ?? 2).clamp(1, 3);
  final (fontSize, lineHeight) = switch (level) {
    1 => (19.0, 1.28),
    3 => (15.0, 1.38),
    _ => (16.0, 1.34),
  };

  return Semantics(
    header: true,
    child: Text(
      text,
      style: ctx.theme.uiStyle(
        fontSize,
        weight: FontWeight.w600,
        height: lineHeight,
        color: ctx.theme.textPrimary,
      ),
    ),
  );
}

Widget _buildText(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final raw = element.props['text'];
  final display = _formatScalar(raw);
  if (display.isEmpty) return const SizedBox.shrink();

  final tone = _stringProp(element, 'tone') ?? 'default';
  final weightToken = _stringProp(element, 'weight') ?? 'regular';
  final tabular = element.props['tabular'] == true;

  final fontWeight = switch (weightToken) {
    'semibold' => FontWeight.w600,
    'medium' => FontWeight.w500,
    _ => FontWeight.w400,
  };

  return Text(
    display,
    style: ctx.theme.uiStyle(
      15,
      color: ctx.theme.toneInk(tone),
      weight: fontWeight,
      tabular: tabular,
    ),
  );
}

Widget _buildCaption(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final raw = element.props['text'];
  final display = _formatScalar(raw);
  if (display.isEmpty) return const SizedBox.shrink();

  final tone = _stringProp(element, 'tone') ?? 'muted';
  return Text(
    display,
    style: ctx.theme.uiStyle(
      13,
      color: ctx.theme.toneInk(tone),
      height: 1.38,
    ),
  );
}

Widget _buildBadge(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final label = (_stringProp(element, 'label') ?? '').trim();
  if (label.isEmpty) return const SizedBox.shrink();

  final tone = _stringProp(element, 'tone') ?? 'default';
  final ink = ctx.theme.toneInk(tone);
  final tintBase =
      tone == 'default' || tone == 'muted' ? ctx.theme.textSecondary : ink;
  final surfaceColor = tintBase.withValues(alpha: 0.11);

  return DecoratedBox(
    decoration: BoxDecoration(
      color: surfaceColor,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ctx.theme.spacingSm,
        vertical: 3,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ctx.theme.uiStyle(
          12,
          weight: FontWeight.w500,
          color: ink,
          height: 1.25,
        ),
      ),
    ),
  );
}

Widget _buildIcon(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final name = _stringProp(element, 'name') ?? '';
  final tone = _stringProp(element, 'tone') ?? 'default';
  final rawSize = _numProp(element, 'size')?.toDouble() ?? 18.0;
  final size = rawSize.isFinite ? rawSize.clamp(12.0, 32.0) : 18.0;

  return Icon(
    resolveUiIcon(name),
    size: size,
    color: ctx.theme.toneInk(tone),
  );
}

Widget _buildPhoto(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final id = (_stringProp(element, 'id') ?? '').trim();
  final captionProp = (_stringProp(element, 'caption') ?? '').trim();
  final aspectToken = _stringProp(element, 'aspect') ?? '16:9';

  // Strictly resolve host-verified turn photo references; never load raw URLs.
  final photo = id.isEmpty ? null : ctx.host.media?.resolvePhoto(id);
  if (photo == null || photo.url.trim().isEmpty) {
    if (captionProp.isEmpty) return const SizedBox.shrink();
    return UiSurfaceBox(
      surface: 'subtle',
      padding: EdgeInsets.symmetric(
        horizontal: ctx.theme.spacingMd,
        vertical: ctx.theme.spacingSm,
      ),
      borderRadius: BorderRadius.circular(ctx.theme.radiusMd),
      child: Text(
        captionProp,
        style: ctx.theme.uiStyle(
          13,
          color: ctx.theme.textSecondary,
          height: 1.38,
        ),
      ),
    );
  }

  final ratio = switch (aspectToken) {
    '4:3' => 4 / 3,
    '1:1' => 1.0,
    '3:4' => 3 / 4,
    _ => 16 / 9,
  };
  final radius = BorderRadius.circular(ctx.theme.radiusMd);
  final effectiveCaption =
      captionProp.isNotEmpty ? captionProp : photo.description.trim();
  final sourceLabel = photo.sourceLabel.trim();
  final canOpen = ctx.host.actions != null;

  Widget buildImageFrame() {
    final image = AspectRatio(
      aspectRatio: ratio,
      child: Image.network(
        photo.url,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        gaplessPlayback: true,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        cacheWidth: (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1, 1600),
        loadingBuilder: (context, child, loadingProgress) {
          if (loadingProgress == null) return child;
          return ColoredBox(
            color: ctx.theme.surfaceSubtle,
            child: Center(
              child: Icon(
                Icons.image_outlined,
                size: 22,
                color: ctx.theme.textTertiary,
              ),
            ),
          );
        },
        errorBuilder: (context, error, stackTrace) {
          return ColoredBox(
            color: ctx.theme.surfaceSubtle,
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(ctx.theme.spacingMd),
                child: Text(
                  effectiveCaption.isNotEmpty
                      ? effectiveCaption
                      : (sourceLabel.isNotEmpty ? sourceLabel : photo.id),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: ctx.theme.uiStyle(
                    13,
                    color: ctx.theme.textSecondary,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    final framed = DecoratedBox(
      decoration: BoxDecoration(
        color: ctx.theme.surfaceSubtle,
        borderRadius: radius,
        border: Border.all(color: ctx.theme.subtleBorder),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: image,
      ),
    );

    return UiPressable(
      enabled: canOpen,
      borderRadius: radius,
      semanticLabel: effectiveCaption.isNotEmpty ? effectiveCaption : photo.id,
      onTap: canOpen
          ? () => ctx.host.actions?.handleAction(
                context,
                AnswerUiOpenPhotoAction(photo),
              )
          : null,
      child: framed,
    );
  }

  return LayoutBuilder(
    builder: (context, constraints) {
      final Widget imageWidget = constraints.hasBoundedWidth
          ? buildImageFrame()
          : SizedBox(width: 240, child: buildImageFrame());

      if (effectiveCaption.isEmpty && sourceLabel.isEmpty) {
        return imageWidget;
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          imageWidget,
          SizedBox(height: ctx.theme.spacingXs + 2),
          if (effectiveCaption.isNotEmpty)
            Text(
              effectiveCaption,
              style: ctx.theme.uiStyle(
                13,
                color: ctx.theme.textSecondary,
                height: 1.38,
              ),
            ),
          if (sourceLabel.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(
                top: effectiveCaption.isNotEmpty ? 2 : 0,
              ),
              child: Text(
                sourceLabel,
                style: ctx.theme.uiStyle(
                  12,
                  color: ctx.theme.textTertiary,
                  height: 1.3,
                ),
              ),
            ),
        ],
      );
    },
  );
}

Widget _buildSparkline(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final raw = element.props['values'];
  final values = <double>[];
  if (raw is List<Object?>) {
    for (final item in raw) {
      if (item is num && item.isFinite) {
        values.add(item.toDouble());
      } else if (item is String) {
        final parsed = double.tryParse(item);
        if (parsed != null && parsed.isFinite) {
          values.add(parsed);
        }
      }
    }
  }

  final tone = _stringProp(element, 'tone') ?? 'accent';
  final color = ctx.theme.toneInk(tone);
  final semanticLabel = values.length >= 2
      ? '${formatUiNumber(values.first)} → ${formatUiNumber(values.last)}'
      : (values.length == 1 ? formatUiNumber(values.first) : null);

  return LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.hasBoundedWidth && constraints.maxWidth > 0
          ? constraints.maxWidth
          : 120.0;
      return Semantics(
        label: semanticLabel,
        child: SizedBox(
          width: width,
          height: _sparklineHeight,
          child: CustomPaint(
            painter: _SparklinePainter(
              values: values,
              color: color,
              paperColor: ctx.theme.paper,
              baselineColor: ctx.theme.subtleBorder,
            ),
          ),
        ),
      );
    },
  );
}

Widget _buildMarkdown(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final text = _stringProp(element, 'text') ?? '';
  if (text.trim().isEmpty) return const SizedBox.shrink();

  final hostBuilder = ctx.host.markdownBuilder;
  if (hostBuilder != null) {
    return hostBuilder(context, text);
  }

  return SelectableText(
    text,
    style: ctx.theme.documentStyle(15),
  );
}

// ── Sparkline Painter ────────────────────────────────────────────────────────

const double _sparklineHeight = 36;

class _SparklinePainter extends CustomPainter {
  const _SparklinePainter({
    required this.values,
    required this.color,
    required this.paperColor,
    required this.baselineColor,
  });

  final List<double> values;
  final Color color;
  final Color paperColor;
  final Color baselineColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    const padLeft = 3.0;
    const padRight = 5.0;
    const padTop = 5.0;
    const padBottom = 5.0;

    final midY = size.height / 2;

    if (values.isEmpty) {
      final paint = Paint()
        ..color = baselineColor
        ..strokeWidth = 1.25
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(padLeft, midY),
        Offset(math.max(padLeft, size.width - padRight), midY),
        paint,
      );
      return;
    }

    if (values.length == 1) {
      final endX = math.max(padLeft, size.width - padRight);
      canvas.drawLine(
        Offset(padLeft, midY),
        Offset(endX, midY),
        Paint()
          ..color = color.withValues(alpha: 0.35)
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round,
      );
      _drawEndpointDot(canvas, Offset(endX, midY));
      return;
    }

    var minVal = values.first;
    var maxVal = values.first;
    for (final v in values) {
      if (v < minVal) minVal = v;
      if (v > maxVal) maxVal = v;
    }

    final plotWidth = math.max(1.0, size.width - padLeft - padRight);
    final plotHeight = math.max(1.0, size.height - padTop - padBottom);
    final span = maxVal - minVal;
    final maxY = padTop + plotHeight;

    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = padLeft + plotWidth * i / (values.length - 1);
      final y = span == 0
          ? padTop + plotHeight / 2
          : padTop + plotHeight * (1.0 - (values[i] - minVal) / span);
      points.add(Offset(x, y));
    }

    // Build smooth Catmull-Rom cubic path with clamped control-point Y values
    // so curves stay crisp without overshooting the 36px viewport.
    final linePath = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 0; i < points.length - 1; i++) {
      final p0 = i > 0 ? points[i - 1] : points[i];
      final p1 = points[i];
      final p2 = points[i + 1];
      final p3 = i + 2 < points.length ? points[i + 2] : points[i + 1];

      final cp1x = p1.dx + (p2.dx - p0.dx) / 6;
      final cp1y = (p1.dy + (p2.dy - p0.dy) / 6).clamp(padTop, maxY);
      final cp2x = p2.dx - (p3.dx - p1.dx) / 6;
      final cp2y = (p2.dy - (p3.dy - p1.dy) / 6).clamp(padTop, maxY);

      linePath.cubicTo(cp1x, cp1y, cp2x, cp2y, p2.dx, p2.dy);
    }

    // Subtle translucent area fill beneath the trend curve.
    final fillPath = Path.from(linePath)
      ..lineTo(points.last.dx, size.height - 1)
      ..lineTo(points.first.dx, size.height - 1)
      ..close();

    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: 0.16),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(fillPath, fillPaint);

    // Trend stroke.
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(linePath, strokePaint);

    // Crisp end-point indicator dot.
    _drawEndpointDot(canvas, points.last);
  }

  void _drawEndpointDot(Canvas canvas, Offset center) {
    canvas.drawCircle(center, 4.0, Paint()..color = paperColor);
    canvas.drawCircle(center, 2.75, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SparklinePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.paperColor != paperColor ||
      oldDelegate.baselineColor != baselineColor ||
      !_doubleListEquals(oldDelegate.values, values);
}

// ── Shared Helpers ───────────────────────────────────────────────────────────

String? _stringProp(UiResolvedElement element, String key) {
  final value = element.props[key];
  if (value == null) return null;
  return value is String ? value : value.toString();
}

num? _numProp(UiResolvedElement element, String key) {
  final value = element.props[key];
  if (value is num && value.isFinite) return value;
  if (value is String) {
    final parsed = num.tryParse(value);
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return null;
}

String _formatScalar(Object? value) {
  if (value == null) return '';
  if (value is num) return formatUiValue(value);
  return value.toString();
}

int? _extractBoxFlex(UiResolvedNode node) {
  if (node is! UiResolvedElement || node.typeName != 'Box') return null;
  final raw = node.props['flex'];
  if (raw is num && raw.isFinite && raw > 0) {
    return raw.round().clamp(1, 12);
  }
  return null;
}

bool _isCompactInlineNode(UiResolvedNode node) {
  if (node is! UiResolvedElement) return false;
  return switch (node.typeName) {
    'Icon' || 'Badge' || 'Spacer' => true,
    _ => false,
  };
}

bool _isExpandableBlockNode(UiResolvedNode node) {
  if (node is! UiResolvedElement) return false;
  return switch (node.typeName) {
    'Box' ||
    'Card' ||
    'Metric' ||
    'Stack' ||
    'Sparkline' ||
    'Photo' ||
    'Progress' ||
    'Callout' =>
      true,
    _ => false,
  };
}

List<Widget> _intersperse(List<Widget> items, Widget separator, bool insert) {
  if (!insert || items.length <= 1) return items;
  final result = <Widget>[];
  for (var i = 0; i < items.length; i++) {
    if (i > 0) result.add(separator);
    result.add(items[i]);
  }
  return result;
}

bool _doubleListEquals(List<double> a, List<double> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
