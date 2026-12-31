import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_typography.dart';
import '../../theme/app_theme_spec.dart';

/// Inline authoring feedback. Decorative strokes never claim generated source
/// or completion; only the owner's last content delta determines waiting.
class ArtifactAuthoringLoading extends StatefulWidget {
  const ArtifactAuthoringLoading(
      {super.key,
      this.application = false,
      this.lastProgressAt,
      this.opening = false});

  /// Applications remain unopened until the user explicitly opens the result.
  final bool application;

  /// Time of the latest real content delta, scoped to this operation.
  final DateTime? lastProgressAt;

  /// Loading a saved document uses loading copy rather than authoring copy.
  final bool opening;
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

  void _syncClock() {
    _clock?.cancel();
    _clock = null;
    if (_visible && TickerMode.of(context) && widget.lastProgressAt != null) {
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
    if (oldWidget.lastProgressAt != widget.lastProgressAt) {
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
            borderRadius: BorderRadius.circular(spec.core.radius.md)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Icon(Icons.code_rounded, size: 18, color: spec.workflowRunning),
                SizedBox(width: spec.core.spacing.xs),
                Expanded(
                    child: Text(label,
                        style: context.uiType(14,
                            color: spec.primaryText, weight: FontWeight.w500))),
              ]),
              SizedBox(height: spec.core.spacing.sm),
              Flexible(
                  fit: FlexFit.loose,
                  child: RepaintBoundary(
                      child: CustomPaint(
                          size: const Size(double.infinity, 96),
                          painter: _CodeStrokes(
                              motion: _motion,
                              surface: spec.toolWorkflowSurface,
                              keyword: spec.workflowRunning,
                              symbol: spec.semantic.state.info,
                              literal: spec.semantic.state.success,
                              ink: spec.markdown.codeForeground)))),
              SizedBox(height: spec.core.spacing.sm),
              Text(
                  _waiting
                      ? '暂未收到新内容，收到后继续'
                      : widget.opening
                          ? '正在加载已保存的内容'
                          : widget.application
                              ? '完成后可打开使用'
                              : '预览就绪后会在这里显示',
                  style: context.uiType(12, color: spec.secondaryText)),
            ]),
      ),
    );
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
  }) : super(repaint: motion);

  final Animation<double> motion;
  final Color surface;
  final Color keyword;
  final Color symbol;
  final Color literal;
  final Color ink;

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

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 20 || size.height <= 12) return;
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
    final style = AppTypography.codeStyle(
        color: ink, fontSize: 11.5, fontWeight: FontWeight.w500, height: 1.25);
    final probe = TextPainter(
        text: TextSpan(text: 'M', style: style),
        textDirection: TextDirection.ltr)
      ..layout();
    final cell = probe.width;
    probe.dispose();

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Subtle active-line band behind the frosted code layer.
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, activeY - 1, size.width, 16),
            const Radius.circular(4)),
        Paint()..color = keyword.withValues(alpha: .055 * (1 - scroll)));

    // Frosted blur layer: preserves syntax rhythm, indentation, and line shape
    // while keeping individual characters unreadable.
    canvas.saveLayer(Offset.zero & size,
        Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 2.75, sigmaY: 2.1));
    final visibleRows = (size.height / rowHeight).ceil() + 1;
    for (var row = -visibleRows; row <= 0; row++) {
      final source = _lines[(index + row + _lines.length) % _lines.length];
      final text = row == 0 ? source.substring(0, typed) : source;
      final y = activeY + row * rowHeight;
      if (y + rowHeight < -4 || y > size.height + 4) continue;
      final depth = ((y + rowHeight) / size.height).clamp(0.0, 1.0);
      final opacity = 0.22 + 0.68 * Curves.easeIn.transform(depth);
      final spans = <TextSpan>[];
      var end = 0;
      for (final match in _tokens.allMatches(text)) {
        if (match.start > end) {
          spans.add(TextSpan(text: text.substring(end, match.start)));
        }
        final value = match.group(0)!;
        final tokenColor = value.startsWith("'") ||
                _number.hasMatch(value) ||
                value == 'true' ||
                value == 'false'
            ? literal
            : _keywords.hasMatch(value)
                ? keyword
                : symbol;
        spans.add(TextSpan(
            text: value,
            style: TextStyle(color: tokenColor.withValues(alpha: opacity))));
        end = match.end;
      }
      if (end < text.length) {
        spans.add(TextSpan(text: text.substring(end)));
      }
      final painter = TextPainter(
          text: TextSpan(
              style: style.copyWith(color: ink.withValues(alpha: opacity * .88)),
              children: spans),
          textDirection: TextDirection.ltr)
        ..layout();
      painter.paint(canvas, Offset(left, y));
      painter.dispose();
    }
    canvas.restore();

    // Soft top and right edge fades so lines emerge smoothly within the card.
    final topFade = ui.Gradient.linear(
        Offset.zero, const Offset(0, 22), [surface, surface.withValues(alpha: 0)]);
    canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width, 22), Paint()..shader = topFade);
    final rightFade = ui.Gradient.linear(
        Offset(size.width - 24, 0),
        Offset(size.width, 0),
        [surface.withValues(alpha: 0), surface]);
    canvas.drawRect(Rect.fromLTWH(size.width - 24, 0, 24, size.height),
        Paint()..shader = rightFade);

    // Softly glowing caret tracking the writing front.
    final caretX = (left + typed * cell).clamp(left, size.width - 6);
    final caretAlpha = (1 - scroll).clamp(0.0, 1.0);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(caretX - 0.5, activeY + 1, 2.5, 12),
            const Radius.circular(1.2)),
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.8)
          ..color = keyword.withValues(alpha: .42 * caretAlpha));
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(caretX, activeY + 1.5, 1.8, 11),
            const Radius.circular(0.9)),
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .45)
          ..color = keyword.withValues(alpha: .82 * caretAlpha));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.surface != surface ||
      old.keyword != keyword ||
      old.symbol != symbol ||
      old.literal != literal ||
      old.ink != ink ||
      old.motion != motion;
}
