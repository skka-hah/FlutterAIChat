import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../contract/answer_ui_ports.dart';
import '../runtime/evaluator.dart';
import '../theme/answer_ui_theme.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

/// Builds native Flutter renderers for Layer A Display, Media, Comparison,
/// DataTable, and Layer C Escape-Hatch (`EmbedVisualization`) components.
Map<String, AnswerUiNodeRenderer> buildDisplayComparisonRenderers() {
  return <String, AnswerUiNodeRenderer>{
    'Card': _renderCard,
    'MediaCard': _renderMediaCard,
    'Carousel': _renderCarousel,
    'PhotoGallery': _renderPhotoGallery,
    'Callout': _renderCallout,
    'KeyValue': _renderKeyValue,
    'Metric': _renderMetric,
    'Progress': _renderProgress,
    'CompareView': _renderCompareView,
    'DataTable': _renderDataTable,
    'EmbedVisualization': _renderEmbedVisualization,
  };
}

// ── 1. Card ──────────────────────────────────────────────────────────────────

Widget _renderCard(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _asNonEmptyString(element.props['title']);
  final subtitle = _asNonEmptyString(element.props['subtitle']);
  final badge = _asNonEmptyString(element.props['badge']);
  final tone = _asNonEmptyString(element.props['tone']) ?? 'default';
  final children = element.children;

  final hasHeader = title != null || subtitle != null || badge != null;
  if (!hasHeader && children.isEmpty) {
    return const SizedBox.shrink();
  }

  return UiSurfaceBox(
    surface: 'paper',
    tone: tone,
    padding: EdgeInsets.all(theme.spacingLg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasHeader) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title != null || subtitle != null)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (title != null)
                        Text(
                          title,
                          style: theme.uiStyle(16, weight: FontWeight.w600),
                        ),
                      if (subtitle != null) ...[
                        if (title != null) const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: theme.uiStyle(13, color: theme.textSecondary),
                        ),
                      ],
                    ],
                  ),
                ),
              if (badge != null) ...[
                if (title != null || subtitle != null)
                  SizedBox(width: theme.spacingSm),
                Flexible(
                  flex: 0,
                  child: _SemanticBadge(
                    label: badge,
                    tone: tone == 'default' ? 'muted' : tone,
                  ),
                ),
              ],
            ],
          ),
          if (children.isNotEmpty) ...[
            SizedBox(height: theme.spacingMd),
            Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            SizedBox(height: theme.spacingMd),
          ],
        ],
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(height: theme.spacingMd),
          ctx.renderNode(children[i]),
        ],
      ],
    ),
  );
}

// ── 2. MediaCard ─────────────────────────────────────────────────────────────

Widget _renderMediaCard(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _asNonEmptyString(element.props['title']) ?? '';
  final photoId = _asNonEmptyString(element.props['photo']);
  final subtitle = _asNonEmptyString(element.props['subtitle']);
  final badge = _asNonEmptyString(element.props['badge']);
  final summary = _asNonEmptyString(element.props['summary']);
  final specs = _parseSpecPairs(element.props['specs']);
  final actions = _asNodeList(element.props['actions']);

  final photoAsset = _resolveValidPhoto(ctx, photoId);

  return UiSurfaceBox(
    surface: 'paper',
    tone: 'default',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (photoAsset != null) ...[
          AspectRatio(
            aspectRatio: 16 / 9,
            child: _VerifiedPhotoView(
              asset: photoAsset,
              ctx: ctx,
              caption: title,
              borderRadius: BorderRadius.zero,
            ),
          ),
          Divider(height: 1, thickness: 1, color: theme.subtleBorder),
        ],
        Padding(
          padding: EdgeInsets.all(theme.spacingLg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: theme.uiStyle(16, weight: FontWeight.w600),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: theme.uiStyle(
                              13,
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (badge != null) ...[
                    SizedBox(width: theme.spacingSm),
                    Flexible(
                      flex: 0,
                      child: _SemanticBadge(label: badge, tone: 'default'),
                    ),
                  ],
                ],
              ),
              if (summary != null) ...[
                SizedBox(height: theme.spacingSm),
                Text(
                  summary,
                  style: theme.documentStyle(14, color: theme.textPrimary),
                ),
              ],
              if (specs.isNotEmpty) ...[
                SizedBox(height: theme.spacingMd),
                _CompactSpecGrid(specs: specs, theme: theme),
              ],
              if (actions.isNotEmpty) ...[
                SizedBox(height: theme.spacingMd),
                Wrap(
                  spacing: theme.spacingSm,
                  runSpacing: theme.spacingSm,
                  children: [
                    for (final action in actions) ctx.renderNode(action),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _CompactSpecGrid extends StatelessWidget {
  const _CompactSpecGrid({
    required this.specs,
    required this.theme,
  });

  final List<(String, String)> specs;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final hasLongValue = specs.any((s) => s.$1.length > 14 || s.$2.length > 18);
        final useTwoColumn =
            specs.length >= 2 && constraints.maxWidth >= 230 && !hasLongValue;

        if (!useTwoColumn) {
          return Container(
            decoration: BoxDecoration(
              color: theme.surfaceSubtle,
              borderRadius: BorderRadius.circular(theme.radiusMd),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: theme.spacingMd,
              vertical: theme.spacingXs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < specs.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, thickness: 1, color: theme.subtleBorder),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.spacingXs + 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 2,
                          child: Text(
                            specs[i].$1,
                            style: theme.uiStyle(12, color: theme.textSecondary),
                          ),
                        ),
                        SizedBox(width: theme.spacingSm),
                        Expanded(
                          flex: 3,
                          child: Text(
                            specs[i].$2,
                            textAlign: TextAlign.end,
                            style: theme.uiStyle(
                              13,
                              weight: FontWeight.w500,
                              tabular: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        }

        final rows = <Widget>[];
        for (var i = 0; i < specs.length; i += 2) {
          final first = specs[i];
          final second = i + 1 < specs.length ? specs[i + 1] : null;
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _buildMiniSpecTile(first)),
                SizedBox(width: theme.spacingSm),
                Expanded(
                  child: second != null
                      ? _buildMiniSpecTile(second)
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) SizedBox(height: theme.spacingSm),
              rows[i],
            ],
          ],
        );
      },
    );
  }

  Widget _buildMiniSpecTile((String, String) spec) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.surfaceSubtle,
        borderRadius: BorderRadius.circular(theme.radiusSm),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.spacingSm + 2,
          vertical: theme.spacingSm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              spec.$1,
              style: theme.uiStyle(11.5, color: theme.textTertiary),
            ),
            const SizedBox(height: 2),
            Text(
              spec.$2,
              style: theme.uiStyle(
                13.5,
                weight: FontWeight.w600,
                tabular: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 3. Carousel ──────────────────────────────────────────────────────────────

Widget _renderCarousel(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final children = element.children;
  if (children.isEmpty) return const SizedBox.shrink();
  if (children.length == 1) {
    return UiSurfaceScope(
      insideCard: false,
      child: ctx.renderNode(children.first),
    );
  }

  return _HorizontalCardDeck(
    theme: ctx.theme,
    itemCount: children.length,
    itemBuilder: (index) => UiSurfaceScope(
      insideCard: false,
      child: ctx.renderNode(children[index]),
    ),
  );
}

class _HorizontalCardDeck extends StatefulWidget {
  const _HorizontalCardDeck({
    required this.theme,
    required this.itemCount,
    required this.itemBuilder,
    this.widthFraction = 0.82,
    this.minCardWidth = 240,
    this.maxCardWidth = 310,
  });

  final AnswerUiThemeData theme;
  final int itemCount;
  final Widget Function(int index) itemBuilder;
  final double widthFraction;
  final double minCardWidth;
  final double maxCardWidth;

  @override
  State<_HorizontalCardDeck> createState() => _HorizontalCardDeckState();
}

class _HorizontalCardDeckState extends State<_HorizontalCardDeck> {
  final ScrollController _controller = ScrollController();
  int _activeIndex = 0;
  double _lastStride = 260;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_handleScroll)
      ..dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!mounted || !_controller.hasClients || _lastStride <= 0) return;
    final maxIdx = math.max(0, widget.itemCount - 1);
    final maxExtent = _controller.position.maxScrollExtent;
    final next = maxExtent > 0
        ? ((_controller.offset / maxExtent) * maxIdx)
            .round()
            .clamp(0, maxIdx)
            .toInt()
        : 0;
    if (next != _activeIndex) {
      setState(() => _activeIndex = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final gap = theme.spacingMd;

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.hasBoundedWidth && constraints.maxWidth > 0
            ? constraints.maxWidth
            : 320.0;
        final desired = (available * widget.widthFraction)
            .clamp(widget.minCardWidth, widget.maxCardWidth);
        final cardWidth = math.min(desired, available);
        _lastStride = cardWidth + gap;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SingleChildScrollView(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.only(right: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < widget.itemCount; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    SizedBox(
                      width: cardWidth,
                      child: widget.itemBuilder(i),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.itemCount > 1) ...[
              SizedBox(height: theme.spacingSm),
              _DeckPageDots(
                count: widget.itemCount,
                activeIndex: _activeIndex.clamp(0, widget.itemCount - 1).toInt(),
                theme: theme,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _DeckPageDots extends StatelessWidget {
  const _DeckPageDots({
    required this.count,
    required this.activeIndex,
    required this.theme,
  });

  final int count;
  final int activeIndex;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    final duration = theme.motion(context, theme.motionQuick);
    if (count > 10) {
      return Semantics(
        label: '${activeIndex + 1} / $count',
        excludeSemantics: true,
        child: Center(
          child: Text(
            '${activeIndex + 1} / $count',
            style: theme.uiStyle(12, color: theme.textTertiary, tabular: true),
          ),
        ),
      );
    }
    final visibleCount = count;

    return Semantics(
      label: '${activeIndex + 1} / $count',
      excludeSemantics: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < visibleCount; i++) ...[
            if (i > 0) const SizedBox(width: 5),
            AnimatedContainer(
              duration: duration,
              curve: Curves.easeOut,
              width: i == activeIndex ? 16 : 5,
              height: 5,
              decoration: BoxDecoration(
                color: i == activeIndex
                    ? theme.textSecondary
                    : theme.border,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── 4. PhotoGallery ──────────────────────────────────────────────────────────

Widget _renderPhotoGallery(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final entries = _parsePhotoEntries(element.props['photos']);
  if (entries.isEmpty) return const SizedBox.shrink();

  final resolved = <(AnswerUiPhotoAsset, String?)>[];
  final unresolvedCaptions = <String>[];

  for (final entry in entries) {
    final asset = _resolveValidPhoto(ctx, entry.$1);
    if (asset != null) {
      resolved.add((asset, entry.$2));
    } else if (entry.$2 != null && entry.$2!.isNotEmpty) {
      unresolvedCaptions.add(entry.$2!);
    }
  }

  if (resolved.isEmpty) {
    if (unresolvedCaptions.isEmpty) return const SizedBox.shrink();
    return UiSurfaceBox(
      surface: 'subtle',
      padding: EdgeInsets.all(theme.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < unresolvedCaptions.length; i++) ...[
            if (i > 0) SizedBox(height: theme.spacingXs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.image_outlined,
                    size: 14,
                    color: theme.textTertiary,
                  ),
                ),
                SizedBox(width: theme.spacingSm),
                Expanded(
                  child: Text(
                    unresolvedCaptions[i],
                    style: theme.uiStyle(13, color: theme.textSecondary),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget buildTile(
    AnswerUiPhotoAsset asset,
    String? caption, {
    required double aspectRatio,
  }) {
    final effectiveCaption = caption ?? _asNonEmptyString(asset.description);
    final radius = BorderRadius.circular(theme.radiusMd);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: theme.subtleBorder),
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: AspectRatio(
              aspectRatio: aspectRatio,
              child: _VerifiedPhotoView(
                asset: asset,
                ctx: ctx,
                caption: effectiveCaption,
                borderRadius: radius,
              ),
            ),
          ),
        ),
        if (effectiveCaption != null) ...[
          const SizedBox(height: 5),
          Text(
            effectiveCaption,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.uiStyle(12, color: theme.textSecondary),
          ),
        ],
      ],
    );
  }

  if (resolved.length == 1) {
    final item = resolved.first;
    return buildTile(item.$1, item.$2, aspectRatio: 16 / 9);
  }

  final rows = <Widget>[];
  for (var i = 0; i < resolved.length; i += 2) {
    final left = resolved[i];
    final right = i + 1 < resolved.length ? resolved[i + 1] : null;
    rows.add(
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: buildTile(left.$1, left.$2, aspectRatio: 4 / 3)),
          SizedBox(width: theme.spacingSm),
          Expanded(
            child: right != null
                ? buildTile(right.$1, right.$2, aspectRatio: 4 / 3)
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) SizedBox(height: theme.spacingSm),
        rows[i],
      ],
    ],
  );
}

// ── 5. Callout ───────────────────────────────────────────────────────────────

Widget _renderCallout(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final title = _asNonEmptyString(element.props['title']) ?? '';
  final bodyRaw = element.props['body'];
  final body = bodyRaw is String ? bodyRaw : formatUiValue(bodyRaw);
  final tone = _asNonEmptyString(element.props['tone']) ?? 'tip';

  final accentColor =
      tone == 'default' ? theme.textSecondary : theme.toneInk(tone);
  final titleColor =
      (tone == 'default' || tone == 'muted') ? theme.textPrimary : accentColor;
  final iconData = switch (tone) {
    'tip' => Icons.lightbulb_outline_rounded,
    'warning' => Icons.warning_amber_rounded,
    'danger' => Icons.error_outline_rounded,
    'positive' => Icons.check_circle_outline_rounded,
    'accent' => Icons.auto_awesome_outlined,
    _ => Icons.info_outline_rounded,
  };

  return UiSurfaceBox(
    surface: 'tinted',
    tone: tone,
    child: Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 3,
          child: ColoredBox(color: accentColor),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            3 + theme.spacingMd,
            theme.spacingMd,
            theme.spacingMd,
            theme.spacingMd,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(iconData, size: 18, color: accentColor),
              ),
              SizedBox(width: theme.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (title.isNotEmpty)
                      Text(
                        title,
                        style: theme.uiStyle(
                          14,
                          weight: FontWeight.w600,
                          color: titleColor,
                        ),
                      ),
                    if (body.trim().isNotEmpty) ...[
                      if (title.isNotEmpty) const SizedBox(height: 3),
                      Text(
                        body,
                        style: theme.documentStyle(
                          14,
                          color: theme.textPrimary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

// ── 6. KeyValue ──────────────────────────────────────────────────────────────

Widget _renderKeyValue(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final items = _parseSpecPairs(element.props['items']);
  if (items.isEmpty) return const SizedBox.shrink();

  return LayoutBuilder(
    builder: (context, constraints) {
      final scaledBody = MediaQuery.textScalerOf(context).scale(14);
      final narrow =
          (constraints.hasBoundedWidth && constraints.maxWidth < 280) ||
              scaledBody > 21;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            Padding(
              padding: EdgeInsets.symmetric(vertical: theme.spacingSm),
              child: narrow
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          items[i].$1,
                          style: theme.uiStyle(12.5, color: theme.textSecondary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          items[i].$2,
                          style: theme.uiStyle(
                            14,
                            weight: FontWeight.w500,
                            tabular: true,
                          ),
                        ),
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 2,
                          child: Text(
                            items[i].$1,
                            style: theme.uiStyle(13.5, color: theme.textSecondary),
                          ),
                        ),
                        SizedBox(width: theme.spacingMd),
                        Expanded(
                          flex: 3,
                          child: Text(
                            items[i].$2,
                            textAlign: TextAlign.end,
                            style: theme.uiStyle(
                              14,
                              weight: FontWeight.w500,
                              tabular: true,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ],
      );
    },
  );
}

// ── 7. Metric ────────────────────────────────────────────────────────────────

Widget _renderMetric(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final label = _asNonEmptyString(element.props['label']) ?? '';
  final rawValue = element.props['value'];
  final unit = _asNonEmptyString(element.props['unit']);
  final delta = _asNonEmptyString(element.props['delta']);
  final tone = _asNonEmptyString(element.props['tone']) ?? 'default';

  final formattedValue =
      rawValue is num ? formatUiNumber(rawValue) : (rawValue?.toString() ?? '—');
  final valueColor = tone == 'default' ? theme.textPrimary : theme.toneInk(tone);

  final showUnit = unit != null && !formattedValue.endsWith(unit);
  final compactUnit =
      unit == '%' || unit == '％' || unit == '°C' || unit == '°F';

  final deltaTone = _resolveDeltaTone(delta);

  return Semantics(
    container: true,
    excludeSemantics: true,
    label: [
      label,
      formatUiValue(rawValue, unit: unit ?? ''),
      if (delta != null) delta,
    ].where((s) => s.isNotEmpty).join(', '),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty)
          Text(
            label,
            style: theme.uiStyle(13, color: theme.textSecondary),
          ),
        SizedBox(height: theme.spacingXs),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: formattedValue,
                style: theme.uiStyle(
                  24,
                  weight: FontWeight.w600,
                  color: valueColor,
                  tabular: true,
                  height: 1.18,
                ),
              ),
              if (showUnit)
                TextSpan(
                  text: compactUnit ? unit : ' $unit',
                  style: theme.uiStyle(
                    14,
                    weight: FontWeight.w400,
                    color: theme.textSecondary,
                  ),
                ),
            ],
          ),
        ),
        if (delta != null) ...[
          SizedBox(height: theme.spacingXs + 2),
          _SemanticBadge(
            label: delta,
            tone: deltaTone,
            tabular: true,
          ),
        ],
      ],
    ),
  );
}

String _resolveDeltaTone(String? delta) {
  if (delta == null) return 'muted';
  final trimmed = delta.trim();
  if (trimmed.startsWith('+') ||
      trimmed.startsWith('↑') ||
      trimmed.startsWith('▲')) {
    return 'positive';
  }
  if (trimmed.startsWith('-') ||
      trimmed.startsWith('−') ||
      trimmed.startsWith('↓') ||
      trimmed.startsWith('▼')) {
    return 'danger';
  }
  return 'muted';
}

// ── 8. Progress ──────────────────────────────────────────────────────────────

Widget _renderProgress(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final label = _asNonEmptyString(element.props['label']) ?? '';
  final rawValue = _asDouble(element.props['value']) ?? 0;
  final rawMax = _asDouble(element.props['max']) ?? 0;
  final unit = _asNonEmptyString(element.props['unit']) ?? '';
  final tone = _asNonEmptyString(element.props['tone']) ?? 'accent';

  final safeMax = rawMax.isFinite && rawMax > 0 ? rawMax : 0.0;
  final safeValue = rawValue.isFinite ? rawValue : 0.0;
  final ratio = safeMax > 0 ? (safeValue / safeMax).clamp(0.0, 1.0) : 0.0;
  final percent = (ratio * 100).round();

  final barColor = tone == 'default' ? theme.accent : theme.toneInk(tone);
  final caption = safeMax > 0
      ? '${formatUiNumber(safeValue)} / ${formatUiValue(safeMax, unit: unit)}'
      : formatUiValue(safeValue, unit: unit);

  return Semantics(
    container: true,
    excludeSemantics: true,
    label: '$label, $percent%, $caption',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.uiStyle(14, weight: FontWeight.w500),
              ),
            ),
            SizedBox(width: theme.spacingSm),
            Text(
              '$percent%',
              style: theme.uiStyle(
                14,
                weight: FontWeight.w600,
                color: barColor,
                tabular: true,
              ),
            ),
          ],
        ),
        SizedBox(height: theme.spacingSm),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 8,
            child: ColoredBox(
              color: theme.surfaceMuted,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AnimatedFractionallySizedBox(
                  duration: theme.motion(context, theme.motionStandard),
                  curve: Curves.easeOutCubic,
                  widthFactor: ratio,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: barColor,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(height: theme.spacingXs + 2),
        Text(
          caption,
          style: theme.uiStyle(12, color: theme.textTertiary, tabular: true),
        ),
      ],
    ),
  );
}

// ── 9. CompareView ───────────────────────────────────────────────────────────

Widget _renderCompareView(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final items = _parseCompareItems(element.props['items']);
  if (items.isEmpty) return const SizedBox.shrink();

  final highlight = _asNonEmptyString(element.props['highlight'])?.toLowerCase();

  bool isHighlighted(_CompareItem item) {
    if (highlight == null) return false;
    return item.title.trim().toLowerCase() == highlight;
  }

  if (items.length == 1) {
    return _CompareOptionCard(
      item: items.first,
      highlighted: isHighlighted(items.first),
      ctx: ctx,
    );
  }

  return LayoutBuilder(
    builder: (context, constraints) {
      final available = constraints.hasBoundedWidth ? constraints.maxWidth : 360.0;
      final fitsSideBySide =
          available >= 520 && items.length <= 3 || available >= 720 && items.length <= 4;

      if (fitsSideBySide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) SizedBox(width: theme.spacingMd),
              Expanded(
                child: _CompareOptionCard(
                  item: items[i],
                  highlighted: isHighlighted(items[i]),
                  ctx: ctx,
                ),
              ),
            ],
          ],
        );
      }

      return _HorizontalCardDeck(
        theme: theme,
        itemCount: items.length,
        widthFraction: 0.84,
        minCardWidth: 248,
        maxCardWidth: 320,
        itemBuilder: (index) => _CompareOptionCard(
          item: items[index],
          highlighted: isHighlighted(items[index]),
          ctx: ctx,
        ),
      );
    },
  );
}

class _CompareItem {
  const _CompareItem({
    required this.title,
    this.badge,
    this.photoId,
    this.specs = const <(String, String)>[],
    this.pros = const <String>[],
    this.cons = const <String>[],
  });

  final String title;
  final String? badge;
  final String? photoId;
  final List<(String, String)> specs;
  final List<String> pros;
  final List<String> cons;
}

class _CompareOptionCard extends StatelessWidget {
  const _CompareOptionCard({
    required this.item,
    required this.highlighted,
    required this.ctx,
  });

  final _CompareItem item;
  final bool highlighted;
  final AnswerUiRenderContext ctx;

  @override
  Widget build(BuildContext context) {
    final theme = ctx.theme;
    final photoAsset = _resolveValidPhoto(ctx, item.photoId);
    final borderColor = highlighted
        ? theme.accent.withValues(
            alpha: theme.brightness == Brightness.dark ? 0.65 : 0.55,
          )
        : theme.subtleBorder;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.paper,
        borderRadius: BorderRadius.circular(theme.radiusLg),
        border: Border.all(
          color: borderColor,
          width: highlighted ? 1.5 : 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(theme.radiusLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (highlighted)
              SizedBox(
                height: 3,
                child: ColoredBox(color: theme.accent),
              ),
            if (photoAsset != null) ...[
              AspectRatio(
                aspectRatio: 16 / 9,
                child: _VerifiedPhotoView(
                  asset: photoAsset,
                  ctx: ctx,
                  caption: item.title,
                  borderRadius: BorderRadius.zero,
                ),
              ),
              Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            ],
            Container(
              color: highlighted
                  ? theme.toneTintSurface('accent')
                  : Colors.transparent,
              padding: EdgeInsets.fromLTRB(
                theme.spacingLg,
                theme.spacingMd,
                theme.spacingLg,
                theme.spacingMd,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (highlighted && item.badge == null) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 2, right: 6),
                      child: Icon(
                        Icons.auto_awesome_outlined,
                        size: 16,
                        color: theme.accent,
                      ),
                    ),
                  ],
                  Expanded(
                    child: Text(
                      item.title,
                      style: theme.uiStyle(15.5, weight: FontWeight.w600),
                    ),
                  ),
                  if (item.badge != null) ...[
                    SizedBox(width: theme.spacingSm),
                    Flexible(
                      flex: 0,
                      child: _SemanticBadge(
                        label: item.badge!,
                        tone: highlighted ? 'accent' : 'default',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (item.specs.isNotEmpty ||
                item.pros.isNotEmpty ||
                item.cons.isNotEmpty)
              Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            if (item.specs.isNotEmpty)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.spacingLg,
                  vertical: theme.spacingXs,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < item.specs.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: theme.subtleBorder,
                        ),
                      Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: theme.spacingSm,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                item.specs[i].$1,
                                style: theme.uiStyle(
                                  12.5,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ),
                            SizedBox(width: theme.spacingSm),
                            Expanded(
                              flex: 3,
                              child: Text(
                                item.specs[i].$2,
                                textAlign: TextAlign.end,
                                style: theme.uiStyle(
                                  13,
                                  weight: FontWeight.w500,
                                  tabular: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            if (item.pros.isNotEmpty || item.cons.isNotEmpty) ...[
              if (item.specs.isNotEmpty)
                Divider(height: 1, thickness: 1, color: theme.subtleBorder),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.spacingLg,
                  theme.spacingMd,
                  theme.spacingLg,
                  theme.spacingMd,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < item.pros.length; i++) ...[
                      if (i > 0) SizedBox(height: theme.spacingXs + 2),
                      _CompareBullet(
                        symbol: '+',
                        color: theme.positive,
                        text: item.pros[i],
                        textColor: theme.textPrimary,
                        theme: theme,
                      ),
                    ],
                    if (item.pros.isNotEmpty && item.cons.isNotEmpty)
                      SizedBox(height: theme.spacingSm),
                    for (var i = 0; i < item.cons.length; i++) ...[
                      if (i > 0) SizedBox(height: theme.spacingXs + 2),
                      _CompareBullet(
                        symbol: '\u2212',
                        color: theme.danger,
                        text: item.cons[i],
                        textColor: theme.textSecondary,
                        theme: theme,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CompareBullet extends StatelessWidget {
  const _CompareBullet({
    required this.symbol,
    required this.color,
    required this.text,
    required this.textColor,
    required this.theme,
  });

  final String symbol;
  final Color color;
  final String text;
  final Color textColor;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 14,
          child: Text(
            symbol,
            style: theme.uiStyle(13.5, weight: FontWeight.w700, color: color),
          ),
        ),
        SizedBox(width: theme.spacingXs),
        Expanded(
          child: Text(
            text,
            style: theme.uiStyle(13, color: textColor),
          ),
        ),
      ],
    );
  }
}

// ── 10. DataTable ────────────────────────────────────────────────────────────

@immutable
class _TableSortState {
  const _TableSortState({
    required this.columnIndex,
    required this.ascending,
  });

  final int columnIndex;
  final bool ascending;

  @override
  bool operator ==(Object other) =>
      other is _TableSortState &&
      other.columnIndex == columnIndex &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(columnIndex, ascending);
}

Widget _renderDataTable(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final columns = _parseColumnHeaders(element.props['columns']);
  if (columns.isEmpty) return const SizedBox.shrink();

  final rows = _parseTableRows(element.props['rows']);
  final sortable = _asBool(element.props['sortable'], fallback: true);
  final title = _asNonEmptyString(element.props['title']);

  final rawSort = ctx.session.readLocal<_TableSortState>(element.path);
  final activeSort = (sortable &&
          rawSort != null &&
          rawSort.columnIndex >= 0 &&
          rawSort.columnIndex < columns.length)
      ? rawSort
      : null;

  // Detect numeric columns so numbers align right with tabular figures.
  final numericCols = List<bool>.generate(columns.length, (colIdx) {
    var sawNonEmpty = false;
    for (final row in rows) {
      if (colIdx >= row.length) continue;
      final cell = row[colIdx];
      if (cell == null) continue;
      final s = cell.toString().trim();
      if (s.isEmpty || s == '—' || s == '-') continue;
      sawNonEmpty = true;
      if (_tryParseSortableNumber(cell) == null) return false;
    }
    return sawNonEmpty;
  });

  // Produce sorted row order without mutating the source list.
  final displayRows = List<List<Object?>>.of(rows);
  if (activeSort != null && displayRows.length > 1) {
    final colIdx = activeSort.columnIndex;
    final indexed = <(int, List<Object?>)>[
      for (var i = 0; i < displayRows.length; i++) (i, displayRows[i]),
    ];
    indexed.sort((a, b) {
      final valA = colIdx < a.$2.length ? a.$2[colIdx] : null;
      final valB = colIdx < b.$2.length ? b.$2[colIdx] : null;
      final cmp = _compareTableCells(valA, valB);
      if (cmp != 0) {
        return activeSort.ascending ? cmp : -cmp;
      }
      return a.$1.compareTo(b.$1);
    });
    for (var i = 0; i < indexed.length; i++) {
      displayRows[i] = indexed[i].$2;
    }
  }

  void handleHeaderTap(int colIdx) {
    if (!sortable) return;
    final next = (activeSort != null && activeSort.columnIndex == colIdx)
        ? _TableSortState(
            columnIndex: colIdx,
            ascending: !activeSort.ascending,
          )
        : _TableSortState(columnIndex: colIdx, ascending: true);
    ctx.session.writeLocal(element.path, next);
  }

  return UiSurfaceBox(
    surface: 'paper',
    tone: 'default',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.spacingLg,
              theme.spacingMd,
              theme.spacingLg,
              theme.spacingMd,
            ),
            child: Text(
              title,
              style: theme.uiStyle(15, weight: FontWeight.w600),
            ),
          ),
          Divider(height: 1, thickness: 1, color: theme.subtleBorder),
        ],
        _ScrollableFadeTable(
          theme: theme,
          columns: columns,
          rows: displayRows,
          numericCols: numericCols,
          sortable: sortable,
          activeSort: activeSort,
          onHeaderTap: handleHeaderTap,
        ),
      ],
    ),
  );
}

class _ScrollableFadeTable extends StatefulWidget {
  const _ScrollableFadeTable({
    required this.theme,
    required this.columns,
    required this.rows,
    required this.numericCols,
    required this.sortable,
    required this.activeSort,
    required this.onHeaderTap,
  });

  final AnswerUiThemeData theme;
  final List<String> columns;
  final List<List<Object?>> rows;
  final List<bool> numericCols;
  final bool sortable;
  final _TableSortState? activeSort;
  final ValueChanged<int> onHeaderTap;

  @override
  State<_ScrollableFadeTable> createState() => _ScrollableFadeTableState();
}

class _ScrollableFadeTableState extends State<_ScrollableFadeTable> {
  final ScrollController _scrollController = ScrollController();
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateFade);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateFade());
  }

  @override
  void didUpdateWidget(_ScrollableFadeTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateFade());
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_updateFade)
      ..dispose();
    super.dispose();
  }

  void _updateFade() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final next = pos.maxScrollExtent > 2 && pos.pixels < pos.maxScrollExtent - 2;
    if (next != _canScrollRight) {
      setState(() => _canScrollRight = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final textScaler = MediaQuery.textScalerOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth =
            constraints.hasBoundedWidth && constraints.maxWidth > 0
                ? constraints.maxWidth
                : 360.0;
        final colWidths = _computeColumnWidths(
          columns: widget.columns,
          rows: widget.rows,
          sortable: widget.sortable,
          textScaler: textScaler,
          availableWidth: availableWidth,
        );

        final table = Table(
          columnWidths: <int, TableColumnWidth>{
            for (var i = 0; i < colWidths.length; i++)
              i: FixedColumnWidth(colWidths[i]),
          },
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: [
            TableRow(
              decoration: BoxDecoration(
                color: theme.surfaceSubtle,
                border: Border(bottom: BorderSide(color: theme.border)),
              ),
              children: [
                for (var c = 0; c < widget.columns.length; c++)
                  _buildHeaderCell(c),
              ],
            ),
            for (var r = 0; r < widget.rows.length; r++)
              TableRow(
                decoration: r < widget.rows.length - 1
                    ? BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: theme.subtleBorder),
                        ),
                      )
                    : null,
                children: [
                  for (var c = 0; c < widget.columns.length; c++)
                    _buildBodyCell(widget.rows[r], c),
                ],
              ),
          ],
        );

        return Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                final m = notification.metrics;
                final next =
                    m.maxScrollExtent > 2 && m.pixels < m.maxScrollExtent - 2;
                if (next != _canScrollRight && mounted) {
                  setState(() => _canScrollRight = next);
                }
                return false;
              },
              child: SingleChildScrollView(
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                child: table,
              ),
            ),
            if (_canScrollRight)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: 24,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          theme.paper.withValues(alpha: 0),
                          theme.paper.withValues(alpha: 0.92),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildHeaderCell(int colIndex) {
    final theme = widget.theme;
    final label = widget.columns[colIndex];
    final isNumeric = widget.numericCols[colIndex];
    final isSorted = widget.activeSort?.columnIndex == colIndex;
    final ascending = widget.activeSort?.ascending ?? true;

    final Widget sortIcon;
    if (!widget.sortable) {
      sortIcon = const SizedBox.shrink();
    } else if (isSorted) {
      sortIcon = Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Icon(
          ascending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
          size: 14,
          color: theme.accent,
        ),
      );
    } else {
      sortIcon = Padding(
        padding: const EdgeInsets.only(left: 3),
        child: Icon(
          Icons.unfold_more_rounded,
          size: 14,
          color: theme.textTertiary.withValues(alpha: 0.6),
        ),
      );
    }

    final inner = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: EdgeInsets.symmetric(
        horizontal: theme.spacingMd,
        vertical: theme.spacingSm,
      ),
      alignment: isNumeric ? Alignment.centerRight : Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              textAlign: isNumeric ? TextAlign.end : TextAlign.start,
              style: theme.uiStyle(
                13,
                weight: FontWeight.w600,
                color: isSorted ? theme.textPrimary : theme.textSecondary,
              ),
            ),
          ),
          sortIcon,
        ],
      ),
    );

    if (!widget.sortable) return inner;

    return UiPressable(
      borderRadius: BorderRadius.zero,
      semanticLabel: label,
      selected: isSorted,
      onTap: () => widget.onHeaderTap(colIndex),
      child: inner,
    );
  }

  Widget _buildBodyCell(List<Object?> row, int colIndex) {
    final theme = widget.theme;
    final isNumeric = widget.numericCols[colIndex];
    final raw = colIndex < row.length ? row[colIndex] : null;
    final text = raw == null
        ? '—'
        : (raw is num ? formatUiNumber(raw) : raw.toString());

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: theme.spacingMd,
        vertical: 10,
      ),
      child: Text(
        text,
        textAlign: isNumeric ? TextAlign.end : TextAlign.start,
        style: theme.uiStyle(
          13.5,
          color: raw == null ? theme.textTertiary : theme.textPrimary,
          tabular: isNumeric,
        ),
      ),
    );
  }
}

List<double> _computeColumnWidths({
  required List<String> columns,
  required List<List<Object?>> rows,
  required bool sortable,
  required TextScaler textScaler,
  required double availableWidth,
}) {
  final charUnit = textScaler.scale(8.5);
  final minCol = textScaler.scale(76).clamp(72.0, 120.0);
  final maxCol = textScaler.scale(220).clamp(180.0, 280.0);

  final widths = List<double>.generate(columns.length, (c) {
    var maxUnits = _visualCharUnits(columns[c]) + (sortable ? 2.4 : 0.0);
    for (final row in rows) {
      if (c >= row.length || row[c] == null) continue;
      final cellText =
          row[c] is num ? formatUiNumber(row[c] as num) : row[c].toString();
      final units = _visualCharUnits(cellText);
      if (units > maxUnits) maxUnits = units;
    }
    return (maxUnits * charUnit + 28).clamp(minCol, maxCol);
  });

  final total = widths.fold<double>(0, (sum, w) => sum + w);
  if (total > 0 && total < availableWidth) {
    final scale = availableWidth / total;
    for (var i = 0; i < widths.length; i++) {
      widths[i] *= scale;
    }
  }
  return widths;
}

double _visualCharUnits(String text) {
  var units = 0.0;
  for (final rune in text.runes) {
    // Approximate CJK / full-width glyphs as 1.75x ASCII characters.
    units += rune > 0x2E7F ? 1.75 : 1.0;
    if (units >= 28) return 28;
  }
  return units;
}

int _compareTableCells(Object? a, Object? b) {
  final emptyA = _isEmptyCell(a);
  final emptyB = _isEmptyCell(b);
  if (emptyA && emptyB) return 0;
  if (emptyA) return 1;
  if (emptyB) return -1;

  final numA = _tryParseSortableNumber(a);
  final numB = _tryParseSortableNumber(b);
  if (numA != null && numB != null) {
    return numA.compareTo(numB);
  }

  final strA = a.toString().trim().toLowerCase();
  final strB = b.toString().trim().toLowerCase();
  return strA.compareTo(strB);
}

bool _isEmptyCell(Object? value) {
  if (value == null) return true;
  final s = value.toString().trim();
  return s.isEmpty || s == '—';
}

final RegExp _sortableNumPattern = RegExp(
  r'^\s*([+\-−]?)\s*(?:[A-Za-z]{1,3}\$|[€£¥￥₩₹$])?\s*([+\-−]?)\s*(\d[\d,]*(?:\.\d+)?)\s*(%|％|[kKMB万亿]?(?:元|美元|日元|欧元|港元|kg|g|mg|km|m|cm|mm|L|ml|GB|MB|KB|TB|h|min|s|ms|°C|°F|℃|℉|件|人|天|年|次|分|小时|元\/月|元\/天)?)?$',
);

double? _tryParseSortableNumber(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value == null) return null;
  final trimmed = value.toString().trim();
  if (trimmed.isEmpty) return null;

  final match = _sortableNumPattern.firstMatch(trimmed);
  if (match == null) return null;

  final signBefore = match.group(1) ?? '';
  final signAfter = match.group(2) ?? '';
  if (signBefore.isNotEmpty && signAfter.isNotEmpty) return null;
  final sign = signBefore.isNotEmpty ? signBefore : signAfter;
  final body = (match.group(3) ?? '').replaceAll(',', '');
  final suffix = (match.group(4) ?? '').trim();

  var parsed = double.tryParse(body);
  if (parsed == null || !parsed.isFinite) return null;
  if (sign == '-' || sign == '−') parsed = -parsed;

  final double multiplier;
  if (suffix.startsWith('k') || suffix.startsWith('K')) {
    multiplier = suffix.startsWith('kg') ||
            suffix.startsWith('km') ||
            suffix.startsWith('KB')
        ? 1.0
        : 1e3;
  } else if (suffix.startsWith('M')) {
    multiplier = suffix.startsWith('MB') ? 1.0 : 1e6;
  } else if (suffix.startsWith('B')) {
    multiplier = 1e9;
  } else if (suffix.startsWith('万')) {
    multiplier = 1e4;
  } else if (suffix.startsWith('亿')) {
    multiplier = 1e8;
  } else {
    multiplier = 1.0;
  }
  return parsed * multiplier;
}

// ── 11. EmbedVisualization ───────────────────────────────────────────────────

Widget _renderEmbedVisualization(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final id = _asNonEmptyString(element.props['id']) ?? '';
  final caption = _asNonEmptyString(element.props['caption']);

  final asset = id.isNotEmpty
      ? ctx.host.media?.resolveVisualization(
          id,
          slotKey: '${ctx.blockKey}:${element.path}',
        )
      : null;

  if (asset != null) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        asset.builder(context),
        if (caption != null) ...[
          SizedBox(height: theme.spacingXs + 2),
          Text(
            caption,
            style: theme.uiStyle(12, color: theme.textTertiary),
          ),
        ],
      ],
    );
  }

  final fallbackLabel = caption ?? id;
  if (fallbackLabel.isEmpty) return const SizedBox.shrink();

  return UiSurfaceBox(
    surface: 'subtle',
    padding: EdgeInsets.symmetric(
      horizontal: theme.spacingMd,
      vertical: theme.spacingSm,
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.auto_graph_outlined,
          size: 15,
          color: theme.textTertiary,
        ),
        SizedBox(width: theme.spacingSm),
        Flexible(
          child: Text(
            fallbackLabel,
            style: theme.uiStyle(13, color: theme.textSecondary),
          ),
        ),
      ],
    ),
  );
}

// ── Shared Local Visual Helpers ──────────────────────────────────────────────

class _SemanticBadge extends StatelessWidget {
  const _SemanticBadge({
    required this.label,
    required this.tone,
    this.tabular = false,
  });

  final String label;
  final String tone;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    final theme = AnswerUiTheme.of(context);
    final isNeutral = tone == 'default' || tone == 'muted';
    final bg = isNeutral ? theme.surfaceSubtle : theme.toneTintSurface(tone);
    final border = isNeutral ? theme.subtleBorder : theme.toneBorder(tone);
    final fg = isNeutral ? theme.textSecondary : theme.toneInk(tone);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.uiStyle(
              12,
              weight: FontWeight.w500,
              color: fg,
              tabular: tabular,
              height: 1.25,
            ),
          ),
        ),
      ),
    );
  }
}

class _VerifiedPhotoView extends StatelessWidget {
  const _VerifiedPhotoView({
    required this.asset,
    required this.ctx,
    this.caption,
    required this.borderRadius,
  });

  final AnswerUiPhotoAsset asset;
  final AnswerUiRenderContext ctx;
  final String? caption;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = ctx.theme;
    final hasActionHandler = ctx.host.actions != null;
    final semanticLabel = caption ??
        _asNonEmptyString(asset.description) ??
        _asNonEmptyString(asset.sourceLabel) ??
        'Photo';

    final image = ColoredBox(
      color: theme.surfaceSubtle,
      child: Image.network(
        asset.url,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        cacheWidth: (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1, 1600),
        loadingBuilder: (context, child, loadingProgress) {
          if (loadingProgress == null) return child;
          return Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: theme.textTertiary,
                value: loadingProgress.expectedTotalBytes != null &&
                        loadingProgress.expectedTotalBytes! > 0
                    ? loadingProgress.cumulativeBytesLoaded /
                        loadingProgress.expectedTotalBytes!
                    : null,
              ),
            ),
          );
        },
        errorBuilder: (context, error, stackTrace) {
          return Center(
            child: Padding(
              padding: EdgeInsets.all(theme.spacingMd),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.image_outlined,
                    size: 22,
                    color: theme.textTertiary,
                  ),
                  if (caption != null && caption!.isNotEmpty) ...[
                    SizedBox(height: theme.spacingXs),
                    Text(
                      caption!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.uiStyle(12, color: theme.textTertiary),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );

    if (!hasActionHandler) {
      return Semantics(image: true, label: semanticLabel, child: image);
    }

    return UiPressable(
      borderRadius: borderRadius,
      pressedScale: 1.0,
      semanticLabel: semanticLabel,
      onTap: () {
        ctx.host.actions?.handleAction(
          context,
          AnswerUiOpenPhotoAction(asset),
        );
      },
      child: image,
    );
  }
}

// ── Strict-Cast-Safe Prop Coercion Helpers ───────────────────────────────────

AnswerUiPhotoAsset? _resolveValidPhoto(
  AnswerUiRenderContext ctx,
  String? photoId,
) {
  if (photoId == null || photoId.trim().isEmpty) return null;
  final asset = ctx.host.media?.resolvePhoto(photoId.trim());
  if (asset == null || asset.url.trim().isEmpty) return null;
  return asset;
}

String? _asNonEmptyString(Object? value) {
  if (value == null) return null;
  final s = value is String ? value.trim() : value.toString().trim();
  return s.isEmpty ? null : s;
}

double? _asDouble(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    return parsed != null && parsed.isFinite ? parsed : null;
  }
  return null;
}

bool _asBool(Object? value, {required bool fallback}) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return fallback;
}

List<UiResolvedNode> _asNodeList(Object? value) {
  if (value is! List<Object?>) return const <UiResolvedNode>[];
  return [
    for (final item in value)
      if (item is UiResolvedNode) item,
  ];
}

List<(String, String)> _parseSpecPairs(Object? raw) {
  if (raw is! List<Object?>) return const <(String, String)>[];
  final pairs = <(String, String)>[];
  for (final item in raw) {
    if (item is List<Object?> && item.length >= 2) {
      final k = _asNonEmptyString(item[0]);
      final v = item[1] is num
          ? formatUiNumber(item[1] as num)
          : (_asNonEmptyString(item[1]) ?? '—');
      if (k != null) pairs.add((k, v));
    } else if (item is Map<Object?, Object?>) {
      final k = _asNonEmptyString(
        item['label'] ?? item['key'] ?? item['k'] ?? item['name'],
      );
      final rawV = item['value'] ?? item['v'];
      final v = rawV is num
          ? formatUiNumber(rawV)
          : (_asNonEmptyString(rawV) ?? '—');
      if (k != null) pairs.add((k, v));
    }
  }
  return pairs;
}

List<(String, String?)> _parsePhotoEntries(Object? raw) {
  if (raw is! List<Object?>) return const <(String, String?)>[];
  final entries = <(String, String?)>[];
  for (final item in raw) {
    if (item is List<Object?> && item.isNotEmpty) {
      final id = _asNonEmptyString(item[0]);
      final caption = item.length >= 2 ? _asNonEmptyString(item[1]) : null;
      if (id != null || caption != null) {
        entries.add((id ?? '', caption));
      }
    } else if (item is String) {
      final id = item.trim();
      if (id.isNotEmpty) entries.add((id, null));
    } else if (item is Map<Object?, Object?>) {
      final id = _asNonEmptyString(
        item['id'] ?? item['photoId'] ?? item['photo'],
      );
      final caption = _asNonEmptyString(item['caption'] ?? item['title']);
      if (id != null || caption != null) {
        entries.add((id ?? '', caption));
      }
    }
  }
  return entries;
}

List<_CompareItem> _parseCompareItems(Object? raw) {
  if (raw is! List<Object?>) return const <_CompareItem>[];
  final items = <_CompareItem>[];
  for (final entry in raw) {
    if (entry is Map<Object?, Object?>) {
      final title = _asNonEmptyString(entry['title'] ?? entry['name']);
      if (title == null) continue;
      items.add(
        _CompareItem(
          title: title,
          badge: _asNonEmptyString(entry['badge']),
          photoId: _asNonEmptyString(entry['photo'] ?? entry['photoId']),
          specs: _parseSpecPairs(entry['specs']),
          pros: _parseStringList(entry['pros']),
          cons: _parseStringList(entry['cons']),
        ),
      );
    } else if (entry is String && entry.trim().isNotEmpty) {
      items.add(_CompareItem(title: entry.trim()));
    }
  }
  return items;
}

List<String> _parseStringList(Object? raw) {
  if (raw is List<Object?>) {
    return [
      for (final item in raw)
        if (_asNonEmptyString(item) != null) _asNonEmptyString(item)!,
    ];
  }
  final single = _asNonEmptyString(raw);
  return single == null ? const <String>[] : <String>[single];
}

List<String> _parseColumnHeaders(Object? raw) {
  if (raw is! List<Object?>) return const <String>[];
  return [
    for (final col in raw) col?.toString().trim() ?? '',
  ];
}

List<List<Object?>> _parseTableRows(Object? raw) {
  if (raw is! List<Object?>) return const <List<Object?>>[];
  final rows = <List<Object?>>[];
  for (final row in raw) {
    if (row is List<Object?>) {
      rows.add(row);
    }
  }
  return rows;
}
