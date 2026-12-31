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
  @override
  void paint(Canvas canvas, Size size) {
    // Two existing lines scroll upward as a new token sequence is typed.
    // The final frame becomes the next cycle's first frame without a reset flash.
    final t = motion.value;
    final write = (t / .76).clamp(0.0, 1.0);
    final scroll =
        Curves.easeInOutCubic.transform(((t - .76) / .24).clamp(0.0, 1.0));
    const lineHeight = 25.0;
    final width = math.min(size.width - 42, 250.0);
    final pen = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 5;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(0, -lineHeight * scroll);
    // Syntax-like tokens are abstract strokes, never fabricated source text.
    const lengths = [.14, .25, .12, .19];
    for (var row = 0; row < 4; row++) {
      final y = 10 + row * lineHeight;
      final opacity = row == 0
          ? 1 - scroll
          : row == 3
              ? scroll
              : 1.0;
      final typed = row < 2
          ? 1.0
          : row == 2
              ? write
              : 0.0;
      final indent = row % 2 == 0 ? 0.0 : 14.0;
      var x = 22.0 + indent;
      // A small gutter and bracket shape give the illustration an editor rhythm.
      pen.color = ink.withValues(alpha: .22 * opacity);
      canvas.drawLine(Offset(2, y), Offset(6, y), pen..strokeWidth = 2);
      pen.strokeWidth = 5;
      for (var token = 0; token < lengths.length; token++) {
        final length = width * lengths[(token + row) % lengths.length];
        final part = (typed * 4 - token).clamp(0.0, 1.0);
        if (part > 0) {
          pen.color = (token == 0 || token == 3 ? accent : ink).withValues(
              alpha: (token == 0 || token == 3 ? .82 : .44) * opacity);
          canvas.drawLine(Offset(x, y), Offset(x + length * part, y), pen);
        }
        if (row == 2 &&
            typed < 1 &&
            typed * 4 >= token &&
            typed * 4 < token + 1) {
          final cursor = x + length * part + 6;
          canvas.drawRRect(
              RRect.fromRectAndRadius(Rect.fromLTWH(cursor, y - 7, 3, 14),
                  const Radius.circular(1)),
              Paint()..color = accent);
          // A local highlight follows the insertion point, not the whole card.
          canvas.drawCircle(Offset(cursor + 1.5, y), 9,
              Paint()..color = accent.withValues(alpha: .08));
        }
        x += length + 9;
      }
      if (row == 2 && typed == 1) {
        canvas.drawRect(Rect.fromLTWH(x - 2, y - 7, 3, 14),
            Paint()..color = accent.withValues(alpha: 1 - scroll));
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.accent != accent || old.ink != ink || old.motion != motion;
}
