import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../models/artifact/application_authoring_progress.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_spec.dart';
import '../../theme/app_typography.dart';
import '../shared/app_icon.dart';
import '../shared/app_surface.dart';
import 'operation_elapsed.dart';

/// Inline authoring feedback. Decorative strokes never claim generated source
/// or completion; only the owner's last content delta determines waiting.
class ArtifactAuthoringLoading extends StatefulWidget {
  const ArtifactAuthoringLoading({
    super.key,
    this.application = false,
    this.lastProgressAt,
    this.opening = false,
    this.startedAt,
    this.applicationProgress,
  });

  /// Applications remain unopened until the user explicitly opens the result.
  final bool application;

  /// Time of the latest real content delta, scoped to this operation.
  final DateTime? lastProgressAt;

  /// Loading a saved document uses loading copy rather than authoring copy.
  final bool opening;

  /// Actual start time of the authoring operation, when known.
  final DateTime? startedAt;

  /// Real-time metadata extracted incrementally while authoring an application.
  final ApplicationAuthoringProgress? applicationProgress;

  /// Number of offscreen frosted-code sprite sheets baked since cache reset.
  @visibleForTesting
  static int get debugSpriteBakeCount => _FrostedCodeSpriteCache.bakeCount;

  /// Disposes and clears all cached offscreen sprite sheets for test isolation.
  @visibleForTesting
  static void debugResetSpriteCache() => _FrostedCodeSpriteCache.reset();

  @override
  State<ArtifactAuthoringLoading> createState() => _AuthoringState();
}

class _AuthoringState extends State<ArtifactAuthoringLoading>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this);
  Timer? _clock;
  ScrollPosition? _position;
  bool _visible = true;
  bool _probePending = false;

  void _probeVisibility() {
    if (_probePending) return;
    _probePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _probePending = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      final bounds = box.localToGlobal(Offset.zero) & box.size;
      final mediaSize = MediaQuery.sizeOf(context);
      final view = View.of(context);
      final window = Offset.zero &
          (mediaSize.isEmpty
              ? view.physicalSize / view.devicePixelRatio
              : mediaSize);
      final viewportBox = viewport is RenderBox ? viewport as RenderBox : null;
      final clip = viewportBox != null && viewportBox.hasSize
          ? (viewportBox.localToGlobal(Offset.zero) & viewportBox.size)
              .intersect(window)
          : window;
      final visible = bounds.overlaps(clip);
      if (visible != _visible) {
        setState(() {
          _visible = visible;
          _syncClock();
          _sync();
        });
      }
    });
  }

  bool get _needsClock =>
      widget.lastProgressAt != null ||
      (widget.application &&
          widget.applicationProgress != null &&
          widget.startedAt != null);

  void _syncClock() {
    _clock?.cancel();
    _clock = null;
    if (_visible && TickerMode.of(context) && _needsClock) {
      _clock =
          Timer.periodic(const Duration(seconds: 1), (_) => setState(_sync));
    }
  }

  bool get _waiting =>
      !widget.opening &&
      widget.lastProgressAt != null &&
      DateTime.now().difference(widget.lastProgressAt!).inSeconds >= 20;

  void _sync() {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final active = _visible &&
        TickerMode.of(context) &&
        !MediaQuery.disableAnimationsOf(context) &&
        !_waiting;
    if (active && !_motion.isAnimating) {
      _motion.repeat(period: spec.core.motion.ambient * 2);
    } else if (!active) {
      _motion.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_probeVisibility);
      _position = position;
      _position?.addListener(_probeVisibility);
    }
    _probeVisibility();
    _syncClock();
    _sync();
  }

  @override
  void didUpdateWidget(ArtifactAuthoringLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lastProgressAt != widget.lastProgressAt ||
        oldWidget.startedAt != widget.startedAt ||
        oldWidget.application != widget.application ||
        (oldWidget.applicationProgress == null) !=
            (widget.applicationProgress == null)) {
      _syncClock();
    }
    _sync();
  }

  @override
  void dispose() {
    _position?.removeListener(_probeVisibility);
    _clock?.cancel();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final appProgress =
        widget.application && !widget.opening ? widget.applicationProgress : null;
    if (appProgress != null) {
      return _buildApplicationCard(context, spec, dpr, appProgress);
    }
    return _buildStandardCard(context, spec, dpr);
  }

  Widget _buildStandardCard(
    BuildContext context,
    AppThemeSpec spec,
    double dpr,
  ) {
    final label = _waiting
        ? '等待新内容'
        : widget.opening
            ? '正在打开页面'
            : '正在生成';
    return Semantics(
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Container(
        key: const Key('artifact-authoring-loading'),
        width: double.infinity,
        padding: EdgeInsets.all(spec.core.spacing.md),
        decoration: BoxDecoration(
          color: spec.toolWorkflowSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              AppIcon(
                LucideIcons.code,
                size: AppIconSize.md,
                color: spec.workflowRunning,
              ),
              SizedBox(width: spec.core.spacing.xs),
              Expanded(
                child: Text(
                  label,
                  style: context.uiType(
                    14,
                    color: spec.primaryText,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ]),
            SizedBox(height: spec.core.spacing.sm),
            _buildViewport(spec, dpr),
            SizedBox(height: spec.core.spacing.sm),
            Text(
              _waiting
                  ? '暂未收到新内容，收到后继续'
                  : widget.opening
                      ? '正在加载已保存的内容'
                      : widget.application
                          ? '完成后可打开使用'
                          : '预览就绪后会在这里显示',
              style: context.uiType(12, color: spec.secondaryText),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildApplicationCard(
    BuildContext context,
    AppThemeSpec spec,
    double dpr,
    ApplicationAuthoringProgress progress,
  ) {
    final spacing = spec.core.spacing;
    final headerTitle = _waiting
        ? '等待新内容'
        : progress.title != null
            ? '正在构建 · ${progress.title}'
            : '正在构建应用';
    final modeBadge = progress.modeBadge;
    final hasModules = progress.modules.isNotEmpty || progress.isWritingSource;
    final elapsedSeconds = widget.startedAt == null
        ? 0
        : DateTime.now().difference(widget.startedAt!).inSeconds;
    final footerText = _formatApplicationFooter(
      waiting: _waiting,
      totalCharacters: progress.totalCharacters,
      elapsedSeconds: elapsedSeconds,
    );

    return Semantics(
      liveRegion: true,
      label: headerTitle,
      excludeSemantics: true,
      child: Container(
        key: const Key('artifact-authoring-loading'),
        width: double.infinity,
        padding: EdgeInsets.all(spacing.md),
        decoration: BoxDecoration(
          color: spec.toolWorkflowSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                AppIcon(
                  progress.runtime.usesThree
                      ? LucideIcons.box
                      : LucideIcons.code,
                  size: AppIconSize.md,
                  color: spec.workflowRunning,
                ),
                SizedBox(width: spacing.xs),
                Expanded(
                  child: Text(
                    headerTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.uiText(
                      AppTextRole.body,
                      color: spec.primaryText,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                if (widget.startedAt != null) ...[
                  SizedBox(width: spacing.xs),
                  OperationElapsed(startedAt: widget.startedAt!),
                ],
              ],
            ),
            if (modeBadge != null || progress.description != null) ...[
              SizedBox(height: spacing.xxs),
              Wrap(
                spacing: spacing.xs,
                runSpacing: spacing.xxs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (modeBadge != null)
                    AppBadge(
                      label: modeBadge,
                      tone: AppBadgeTone.active,
                    ),
                  if (progress.description != null)
                    Text(
                      progress.description!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.uiText(
                        AppTextRole.micro,
                        color: spec.secondaryText,
                        weight: FontWeight.w400,
                      ),
                    ),
                ],
              ),
            ],
            SizedBox(height: spacing.sm),
            _buildViewport(spec, dpr),
            if (hasModules) ...[
              SizedBox(height: spacing.sm),
              _ModuleProgressStrip(progress: progress),
            ],
            SizedBox(height: spacing.sm),
            Text(
              footerText,
              style: context.uiText(
                AppTextRole.micro,
                color: spec.secondaryText,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewport(AppThemeSpec spec, double dpr) {
    // During an AnimatedTheme transition, `spec.semantic` lerps per frame while
    // `spec.id` snaps at the midpoint. Resolve the canonical palette for
    // registered themes so mid-transition frames never thrash the sprite cache.
    final spriteSpec = AppThemeSpec.resolveById(spec.id) ?? spec;
    return Flexible(
      fit: FlexFit.loose,
      child: RepaintBoundary(
        child: CustomPaint(
          size: const Size(double.infinity, 96),
          painter: _CodeStrokes(
            motion: _motion,
            surface: spec.toolWorkflowSurface,
            keyword: spriteSpec.workflowRunning,
            symbol: spriteSpec.semantic.state.info,
            literal: spriteSpec.semantic.state.success,
            ink: spriteSpec.markdown.codeForeground,
            devicePixelRatio: dpr,
          ),
        ),
      ),
    );
  }

  static String _formatApplicationFooter({
    required bool waiting,
    required int totalCharacters,
    required int elapsedSeconds,
  }) {
    if (waiting) return '暂未收到新内容，收到后继续';
    final hint = elapsedSeconds >= 10
        ? '可先切换其他对话，完成后会提醒你'
        : '完成后可打开使用';
    if (totalCharacters <= 0) return hint;
    return '已生成 ${_formatByteSize(totalCharacters)} · $hint';
  }
}

class _ModuleProgressStrip extends StatelessWidget {
  const _ModuleProgressStrip({required this.progress});

  final ApplicationAuthoringProgress progress;

  static const int _maxVisibleChips = 5;

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final spacing = spec.core.spacing;

    final entries = <_ModuleChipEntry>[
      for (final module in progress.modules)
        _ModuleChipEntry(
          name: module.name,
          receivedCharacters: module.receivedCharacters,
          completed: module.completed,
        ),
      if (progress.isWritingSource)
        _ModuleChipEntry(
          name: '入口代码',
          receivedCharacters: progress.sourceCharacters,
          completed: progress.sourceCompleted,
        ),
    ];
    if (entries.isEmpty) return const SizedBox.shrink();

    final hiddenCount = entries.length > _maxVisibleChips
        ? entries.length - (_maxVisibleChips - 1)
        : 0;
    final visibleEntries = hiddenCount > 0
        ? entries.sublist(entries.length - (_maxVisibleChips - 1))
        : entries;

    return Wrap(
      spacing: spacing.xxs + 2,
      runSpacing: spacing.xxs + 2,
      children: [
        if (hiddenCount > 0)
          AppBadge(label: '+$hiddenCount', tone: AppBadgeTone.neutral),
        for (final entry in visibleEntries) _ModuleChip(entry: entry),
      ],
    );
  }
}

class _ModuleChipEntry {
  const _ModuleChipEntry({
    required this.name,
    required this.receivedCharacters,
    required this.completed,
  });

  final String name;
  final int receivedCharacters;
  final bool completed;
}

class _ModuleChip extends StatelessWidget {
  const _ModuleChip({required this.entry});

  final _ModuleChipEntry entry;

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final radius = spec.core.radius.sm;
    final active = !entry.completed;
    final bgColor = active
        ? spec.workflowRunning.withValues(alpha: 0.10)
        : spec.structuredSurface;
    final label = active && entry.receivedCharacters > 0
        ? '${entry.name} · ${_formatByteSize(entry.receivedCharacters)}'
        : entry.name;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (active)
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: spec.workflowRunning,
                shape: BoxShape.circle,
              ),
            )
          else
            AppIcon(
              LucideIcons.check,
              size: 12,
              color: spec.workflowSuccess,
            ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.uiText(
                AppTextRole.micro,
                color: active ? spec.workflowRunning : spec.secondaryText,
                weight: active ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  return '${(bytes / 1024).toStringAsFixed(1)} KB';
}

/// Offscreen pre-baked frosted-code texture sheet shared per theme palette.
class _FrostedCodeSprite {
  _FrostedCodeSprite({
    required this.image,
    required this.cellWidth,
    required this.scale,
    required this.logicalWidth,
    required this.slotHeight,
    required this.padX,
    required this.padY,
    required this.lineCount,
  });

  final ui.Image image;
  final double cellWidth;
  final double scale;
  final double logicalWidth;
  final double slotHeight;
  final double padX;
  final double padY;
  final int lineCount;
  bool disposed = false;

  void dispose() {
    if (disposed) return;
    disposed = true;
    image.dispose();
  }
}

class _SpriteCacheKey {
  const _SpriteCacheKey({
    required this.keywordArgb,
    required this.symbolArgb,
    required this.literalArgb,
    required this.inkArgb,
    required this.scaleBucket,
    required this.fontKey,
  });

  final int keywordArgb;
  final int symbolArgb;
  final int literalArgb;
  final int inkArgb;
  final int scaleBucket;
  final String fontKey;

  @override
  bool operator ==(Object other) =>
      other is _SpriteCacheKey &&
      keywordArgb == other.keywordArgb &&
      symbolArgb == other.symbolArgb &&
      literalArgb == other.literalArgb &&
      inkArgb == other.inkArgb &&
      scaleBucket == other.scaleBucket &&
      fontKey == other.fontKey;

  @override
  int get hashCode => Object.hash(
        keywordArgb,
        symbolArgb,
        literalArgb,
        inkArgb,
        scaleBucket,
        fontKey,
      );
}

class _FrostedCodeSpriteCache {
  static const int _maxEntries = 4;
  static const double _logicalWidth = 440.0;
  static const double _slotHeight = 32.0;
  static const double _padX = 8.0;
  static const double _padY = 8.0;

  static final Map<_SpriteCacheKey, _FrostedCodeSprite> _entries =
      <_SpriteCacheKey, _FrostedCodeSprite>{};

  static int bakeCount = 0;

  static _FrostedCodeSprite acquire({
    required Color keyword,
    required Color symbol,
    required Color literal,
    required Color ink,
    required double devicePixelRatio,
    required List<String> lines,
    required RegExp tokens,
    required RegExp keywords,
    required RegExp number,
  }) {
    final style = AppTypography.codeStyle(
      color: ink,
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 1.25,
    );
    // Bucket pixel scale to 0.5 steps in [1.0, 2.0] so the blur texture stays
    // crisp without thrashing across fractional DPR changes.
    final scaleBucket = (devicePixelRatio * 2).round().clamp(2, 4);
    final scale = scaleBucket / 2.0;
    final key = _SpriteCacheKey(
      keywordArgb: keyword.toARGB32(),
      symbolArgb: symbol.toARGB32(),
      literalArgb: literal.toARGB32(),
      inkArgb: ink.toARGB32(),
      scaleBucket: scaleBucket,
      fontKey: '${style.fontFamily ?? ''}:${style.fontSize ?? 12}',
    );

    final cached = _entries.remove(key);
    if (cached != null && !cached.disposed) {
      _entries[key] = cached;
      return cached;
    }

    final baked = _bake(
      style: style,
      keyword: keyword,
      symbol: symbol,
      literal: literal,
      ink: ink,
      scale: scale,
      lines: lines,
      tokens: tokens,
      keywords: keywords,
      number: number,
    );
    bakeCount++;
    _entries[key] = baked;
    while (_entries.length > _maxEntries) {
      final oldestKey = _entries.keys.first;
      _entries.remove(oldestKey)?.dispose();
    }
    return baked;
  }

  static _FrostedCodeSprite _bake({
    required TextStyle style,
    required Color keyword,
    required Color symbol,
    required Color literal,
    required Color ink,
    required double scale,
    required List<String> lines,
    required RegExp tokens,
    required RegExp keywords,
    required RegExp number,
  }) {
    final probe = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final cellWidth = probe.width;
    probe.dispose();

    final logicalHeight = lines.length * _slotHeight;
    final pixelWidth = (_logicalWidth * scale).ceil();
    final pixelHeight = (logicalHeight * scale).ceil();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, pixelWidth.toDouble(), pixelHeight.toDouble()),
    );
    canvas.scale(scale, scale);

    // Single offscreen blur pass across all decorative lines. Each line sits in
    // its own 32px vertical slot so vertical blur halos never bleed into
    // neighboring rows when blitted independently per frame.
    canvas.saveLayer(
      Rect.fromLTWH(0, 0, _logicalWidth, logicalHeight),
      Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 2.75, sigmaY: 2.1),
    );
    for (var i = 0; i < lines.length; i++) {
      final text = lines[i];
      final spans = <TextSpan>[];
      var end = 0;
      for (final match in tokens.allMatches(text)) {
        if (match.start > end) {
          spans.add(TextSpan(text: text.substring(end, match.start)));
        }
        final value = match.group(0)!;
        final tokenColor = value.startsWith("'") ||
                number.hasMatch(value) ||
                value == 'true' ||
                value == 'false'
            ? literal
            : keywords.hasMatch(value)
                ? keyword
                : symbol;
        spans.add(TextSpan(
          text: value,
          style: TextStyle(color: tokenColor),
        ));
        end = match.end;
      }
      if (end < text.length) {
        spans.add(TextSpan(text: text.substring(end)));
      }
      final painter = TextPainter(
        text: TextSpan(
          style: style.copyWith(color: ink.withValues(alpha: 0.88)),
          children: spans,
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(_padX, i * _slotHeight + _padY));
      painter.dispose();
    }
    canvas.restore();

    final picture = recorder.endRecording();
    final image = picture.toImageSync(pixelWidth, pixelHeight);
    picture.dispose();

    return _FrostedCodeSprite(
      image: image,
      cellWidth: cellWidth,
      scale: scale,
      logicalWidth: _logicalWidth,
      slotHeight: _slotHeight,
      padX: _padX,
      padY: _padY,
      lineCount: lines.length,
    );
  }

  static void reset() {
    for (final sprite in _entries.values) {
      sprite.dispose();
    }
    _entries.clear();
    bakeCount = 0;
  }
}

class _CodeStrokes extends CustomPainter {
  _CodeStrokes({
    required this.motion,
    required this.surface,
    required this.keyword,
    required this.symbol,
    required this.literal,
    required this.ink,
    required this.devicePixelRatio,
  }) : super(repaint: motion);

  final Animation<double> motion;
  final Color surface;
  final Color keyword;
  final Color symbol;
  final Color literal;
  final Color ink;
  final double devicePixelRatio;

  _FrostedCodeSprite? _sprite;

  // Fixed decorative source, never connected to the user's generated content.
  // Realistic syntax structure survives the frosted blur while words remain
  // unreadable.
  static const _lines = [
    'export function buildViewport(config, bounds) {',
    '  const metrics = resolveMetrics(config, bounds.width);',
    '  const layers = config.nodes.map((node, index) => ({',
    "    id: node.key ?? 'layer-' + index, active: true,",
    '    frame: computeFrame(node.layout, metrics.scale),',
    '    style: mergeSurface(config.palette, node.tone),',
    '  }));',
    '  if (layers.length === 0) return emptySurface(metrics);',
    '  return composeCanvas({ layers, easing: 0.24, fit: true });',
    '}',
  ];
  static final _tokens = RegExp(
      r"'[^']*'?|\b(?:export|function|const|return|if|true|false)\b|\b\d+(?:\.\d+)?\b|\b[a-z][A-Za-z0-9]*(?=\s*\()");
  static final _keywords = RegExp(r'^(?:export|function|const|return|if)$');
  static final _number = RegExp(r'^\d');

  _FrostedCodeSprite _resolveSprite() {
    final current = _sprite;
    if (current != null && !current.disposed) return current;
    final acquired = _FrostedCodeSpriteCache.acquire(
      keyword: keyword,
      symbol: symbol,
      literal: literal,
      ink: ink,
      devicePixelRatio: devicePixelRatio,
      lines: _lines,
      tokens: _tokens,
      keywords: _keywords,
      number: _number,
    );
    _sprite = acquired;
    return acquired;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 20 || size.height <= 12) return;
    final sprite = _resolveSprite();
    final phase = motion.value * _lines.length;
    final index = phase.floor() % _lines.length;
    final t = phase - phase.floor();
    final scroll =
        Curves.easeInOutCubic.transform(((t - .78) / .22).clamp(0.0, 1.0));
    const rowHeight = 16.5;
    const left = 2.0;
    final activeY = size.height - rowHeight - 2 - rowHeight * scroll;
    final currentLine = _lines[index];
    final indent = currentLine.length - currentLine.trimLeft().length;
    final contentLen = currentLine.length - indent;
    final typeCurve =
        Curves.easeOutCubic.transform((t / .72).clamp(0.0, 1.0));
    final typed = indent + (typeCurve * contentLen).round();

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Subtle active-line band behind the frosted code layer.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, activeY - 1, size.width, 16),
        const Radius.circular(4),
      ),
      Paint()..color = keyword.withValues(alpha: .055 * (1 - scroll)),
    );

    // Fast sprite blitting: zero per-frame TextPainter, zero saveLayer, zero
    // blur shaders. Each visible row samples its pre-blurred slot directly.
    final visibleRows = (size.height / rowHeight).ceil() + 1;
    final rowPaint = Paint()..filterQuality = FilterQuality.low;
    final scale = sprite.scale;
    final maxDrawWidth = math.min(
      sprite.logicalWidth,
      size.width - left + sprite.padX + 4.0,
    );
    for (var row = -visibleRows; row <= 0; row++) {
      final lineIndex = (index + row + _lines.length) % _lines.length;
      final y = activeY + row * rowHeight;
      if (y + rowHeight < -4 || y > size.height + 4) continue;
      final drawWidth = row == 0
          ? (typed == 0
              ? 0.0
              : (sprite.padX + typed * sprite.cellWidth + 2.0)
                  .clamp(0.0, maxDrawWidth))
          : maxDrawWidth;
      if (drawWidth <= 0) continue;

      final depth = ((y + rowHeight) / size.height).clamp(0.0, 1.0);
      final opacity = 0.22 + 0.68 * Curves.easeIn.transform(depth);
      rowPaint.color = Color.fromRGBO(255, 255, 255, opacity);

      final srcRect = Rect.fromLTWH(
        0,
        lineIndex * sprite.slotHeight * scale,
        drawWidth * scale,
        sprite.slotHeight * scale,
      );
      final dstRect = Rect.fromLTWH(
        left - sprite.padX,
        y - sprite.padY,
        drawWidth,
        sprite.slotHeight,
      );
      canvas.drawImageRect(sprite.image, srcRect, dstRect, rowPaint);
    }

    // Soft top and right edge fades so lines emerge smoothly within the card.
    final topFade = ui.Gradient.linear(
      Offset.zero,
      const Offset(0, 22),
      [surface, surface.withValues(alpha: 0)],
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, 22),
      Paint()..shader = topFade,
    );
    final rightFade = ui.Gradient.linear(
      Offset(size.width - 24, 0),
      Offset(size.width, 0),
      [surface.withValues(alpha: 0), surface],
    );
    canvas.drawRect(
      Rect.fromLTWH(size.width - 24, 0, 24, size.height),
      Paint()..shader = rightFade,
    );

    // Layered soft-alpha caret tracking the writing front (zero MaskFilter).
    final caretX = (left + typed * sprite.cellWidth).clamp(left, size.width - 6);
    final caretAlpha = (1 - scroll).clamp(0.0, 1.0);
    if (caretAlpha > 0.01) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(caretX - 1.5, activeY + 0.2, 4.8, 13.6),
          const Radius.circular(2.4),
        ),
        Paint()..color = keyword.withValues(alpha: .16 * caretAlpha),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(caretX - 0.5, activeY + 1.0, 2.8, 12.0),
          const Radius.circular(1.4),
        ),
        Paint()..color = keyword.withValues(alpha: .34 * caretAlpha),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(caretX, activeY + 1.5, 1.8, 11.0),
          const Radius.circular(0.9),
        ),
        Paint()..color = keyword.withValues(alpha: .86 * caretAlpha),
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.surface != surface ||
      old.keyword != keyword ||
      old.symbol != symbol ||
      old.literal != literal ||
      old.ink != ink ||
      old.devicePixelRatio != devicePixelRatio ||
      old.motion != motion;
}
