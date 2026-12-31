import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../../theme/app_control_style.dart';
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
      _motion.repeat(period: spec.core.motion.ambient);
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
            : widget.application
                ? '正在编写应用'
                : '正在编写图解';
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
              SizedBox(height: spec.core.spacing.md),
              Flexible(
                  fit: FlexFit.loose,
                  child: RepaintBoundary(
                      child: CustomPaint(
                          size: const Size(double.infinity, 86),
                          painter: _CodeStrokes(_motion, spec.workflowRunning,
                              spec.secondaryText)))),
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
  _CodeStrokes(this.motion, this.accent, this.ink) : super(repaint: motion);
  final Animation<double> motion;
  final Color accent;
  final Color ink;

  // Original abstract handwriting. Each row repeats after a scroll so that
  // the last frame and next cycle share the same geometry.
  Path _line() {
    final path = Path()..moveTo(0, 0);
    for (var i = 0; i < 12; i++) {
      final x = i * 11.0;
      final rise = i % 3 == 0 ? 7.0 : 4.0;
      path.cubicTo(x + 3, -rise, x + 7, -rise - 1, x + 5, 1);
      path.cubicTo(x + 3, 6, x + 8, 2, x + 11, 0);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = motion.value;
    // Two brisk lines per ambient cycle, with an airborne return between them.
    final first = t < .43;
    final returning = t >= .43 && t < .52;
    final second = t >= .52 && t < .92;
    final writeA = Curves.easeInOutSine.transform((t / .43).clamp(0.0, 1.0));
    final writeB =
        Curves.easeInOutSine.transform(((t - .52) / .40).clamp(0.0, 1.0));
    final reset =
        Curves.easeInOutCubic.transform(((t - .92) / .08).clamp(0.0, 1.0));
    final path = _line();
    final metric = path.computeMetrics().first;
    const step = 19.0;
    final left = (size.width - 168) / 2;
    final base = 40.0 - step * 2 * reset;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.35;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(left, 0);
    // Old ink stays quiet; the active pen carries the emphasis.
    for (var row = -2; row <= 1; row++) {
      final y = base + row * step;
      final progress = row < 0
          ? 1.0
          : row == 0
              ? writeA
              : writeB;
      if (progress == 0) continue;
      final opacity = ((y + 5) / 64).clamp(0.0, .64);
      stroke.color = ink.withValues(alpha: opacity);
      canvas.save();
      canvas.translate(0, y);
      canvas.drawPath(metric.extractPath(0, metric.length * progress), stroke);
      canvas.restore();
    }

    Offset tip;
    var lift = 0.0;
    var angle = .48;
    if (first || second) {
      final progress = first ? writeA : writeB;
      final tangent = metric.getTangentForOffset(metric.length * progress)!;
      tip = tangent.position + Offset(0, base + (first ? 0 : step));
      // Small wrist turns follow the actual nib motion, never random shaking.
      angle += math.sin(progress * math.pi * 24) * .10;
    } else if (returning) {
      final q = Curves.easeInOutCubic.transform((t - .43) / .09);
      lift = math.sin(q * math.pi);
      tip = Offset(132 * (1 - q), base + step * q - 12 * lift);
      angle -= lift * .25;
    } else {
      final q = reset;
      lift = math.sin(q * math.pi);
      tip = Offset(132 * (1 - q), base + step + step * q - 12 * lift);
      angle -= lift * .25;
    }
    // A short fine nib keeps the illustration light and legible at chat size.
    canvas.save();
    canvas.translate(tip.dx, tip.dy);
    canvas.rotate(angle);
    final body = Paint()..color = accent;
    canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-2.8, -30, 5.6, 23),
            const Radius.circular(1.6)),
        body);
    canvas.drawPath(
        Path()
          ..moveTo(-2.8, -7)
          ..lineTo(2.8, -7)
          ..lineTo(0, 0)
          ..close(),
        Paint()..color = ink.withValues(alpha: .9));
    canvas.drawLine(
        const Offset(-1, -26),
        const Offset(-1, -10),
        Paint()
          ..color = ink.withValues(alpha: .25)
          ..strokeWidth = .7);
    canvas.drawLine(
        const Offset(-2.5, -8),
        const Offset(2.5, -8),
        Paint()
          ..color = ink.withValues(alpha: .5)
          ..strokeWidth = 1);
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.accent != accent || old.ink != ink || old.motion != motion;
}
