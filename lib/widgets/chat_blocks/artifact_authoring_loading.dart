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

  // Decorative micro-strokes contain no text or source data. Ratios occupy
  // the available chat width on phones and wider hosts alike.
  static const _lengths = [.91, .79, .96, .72, .88, .98, .82, .93];
  static const _indents = [0, 2, 4, 4, 2, 4, 2, 0];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 20) return;
    final phase = motion.value * _lengths.length;
    final index = phase.floor() % _lengths.length;
    final t = phase - phase.floor();
    final scroll =
        Curves.easeInOutCubic.transform(((t - .82) / .18).clamp(0.0, 1.0));
    const columns = 52;
    const left = 5.0;
    const rowHeight = 16.0;
    final cell = (size.width - 16) / columns;
    final activeY = 72 - rowHeight * scroll;
    final activeCount = (columns * _lengths[index]).floor();
    final typed = ((t / .72).clamp(0.0, 1.0) * activeCount).floor();
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, activeY - 4, size.width, 15),
            const Radius.circular(3)),
        Paint()..color = accent.withValues(alpha: .035 * (1 - scroll)));
    final stroke = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (var row = -4; row <= 0; row++) {
      final line = (index + row + _lengths.length) % _lengths.length;
      final count = row == 0 ? typed : (columns * _lengths[line]).floor();
      final y = activeY + row * rowHeight;
      final fade = ((y + 5) / 65).clamp(0.0, 1.0);
      for (var c = _indents[line]; c < count; c++) {
        // Unequal token gaps, indentation and syntax-toned clusters create
        // an editor texture without recognisable letters, words or code.
        if ((c + line * 3) % 11 == 0 || (c + line) % 17 == 0) continue;
        final x = left + c * cell;
        final height = 3.0 + (c * 7 + line * 3) % 4;
        stroke.color = ((c ~/ 7 + line) % 3 == 0 ? accent : ink)
            .withValues(alpha: .48 * fade);
        canvas.drawLine(
            Offset(x, y), Offset(x + cell * .36, y - height), stroke);
        if (c % 3 == 0) {
          canvas.drawLine(
              Offset(x, y - 2), Offset(x + cell * .52, y - 2), stroke);
        }
      }
    }
    final caretX = left + math.max(typed, _indents[index]) * cell;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(caretX, activeY - 7, 1.5, 10),
            const Radius.circular(.7)),
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .45)
          ..color = accent.withValues(alpha: .8 * (1 - scroll)));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.accent != accent || old.ink != ink || old.motion != motion;
}
