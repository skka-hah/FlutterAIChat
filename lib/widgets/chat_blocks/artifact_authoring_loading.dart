import 'dart:async';
import 'dart:math' as math;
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

  // Symbolic placeholders convey code authoring without claiming to show the
  // generated source. The four-line ring keeps scroll boundaries continuous.
  static const _lines = [
    'const … = {',
    '  …: (…) => {',
    '    return …;',
    '  } };'
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final phase = motion.value * _lines.length;
    final index = phase.floor() % _lines.length;
    final t = phase - phase.floor();
    final scroll =
        Curves.easeInOutCubic.transform(((t - .84) / .16).clamp(0.0, 1.0));
    final active = _lines[index];
    // Short bursts separated by small pauses resemble deliberate typing.
    final typing = (t / .72).clamp(0.0, 1.0);
    final count = (typing * active.length).floor();
    const rowHeight = 21.0;
    const left = 35.0;
    final style =
        AppTypography.codeStyle(color: ink, fontSize: 13, height: 1.3);
    final probe = TextPainter(
        text: TextSpan(text: 'M', style: style),
        textDirection: TextDirection.ltr)
      ..layout();
    final cell = probe.width;
    probe.dispose();
    final width = math.min(size.width - left - 12, cell * 25);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final activeY = 56 - scroll * rowHeight;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(27, activeY - 1, width + 12, 20),
            const Radius.circular(4)),
        Paint()..color = accent.withValues(alpha: .055 * (1 - scroll)));
    canvas.drawLine(
        const Offset(24, 4),
        Offset(24, size.height - 4),
        Paint()
          ..color = ink.withValues(alpha: .12)
          ..strokeWidth = .7);
    for (var row = -2; row <= 0; row++) {
      final lineIndex = (index + row + _lines.length) % _lines.length;
      final source = _lines[lineIndex];
      final visible = row == 0 ? count : source.length;
      final y = activeY + row * rowHeight;
      final opacity = row == -2
          ? .48 * (1 - scroll)
          : row == -1
              ? .55
              : .86;
      void glyph(String text, double x, Color color) {
        final painter = TextPainter(
            text: TextSpan(text: text, style: style.copyWith(color: color)),
            textDirection: TextDirection.ltr)
          ..layout();
        painter.paint(canvas, Offset(x, y));
        painter.dispose();
      }

      glyph('·', 8, ink.withValues(alpha: .3));
      for (var c = 0; c < visible; c++) {
        final ch = source[c];
        final syntax = '<>{}[]()/'.contains(ch);
        glyph(ch, left + c * cell,
            (syntax ? accent : ink).withValues(alpha: opacity));
      }
    }
    // Keep the caret crisp; a brief hold after the closing bracket makes the
    // return readable without flashing or shifting surrounding chat content.
    final cursorAlpha = t < .72 ? 1.0 : .55 + .45 * math.cos((t - .72) * 18);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(left + count * cell + 1, activeY + 1, 1.5, 14),
            const Radius.circular(.6)),
        Paint()..color = accent.withValues(alpha: cursorAlpha * (1 - scroll)));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CodeStrokes old) =>
      old.accent != accent || old.ink != ink || old.motion != motion;
}
