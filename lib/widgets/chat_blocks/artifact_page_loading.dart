import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_spec.dart';

/// A native waiting state while an HTML document has no visible content yet.
/// Keep its footprint stable when a WebView mounts, moves or resumes.
class ArtifactPageLoading extends StatelessWidget {
  const ArtifactPageLoading({
    super.key,
    required this.height,
    required this.generating,
  });

  /// Initial reservation before the document reports its layout.
  static const initialHeight = 440.0;

  /// Current row extent, including measurements restored from page storage.
  final double height;

  /// True only while the source is still being generated.
  final bool generating;

  @override
  Widget build(BuildContext context) {
    final spec =
        Theme.of(context).extension<AppThemeSpec>() ?? AppThemeSpec.light();
    final spacing = spec.core.spacing;
    final motion = context.motionDuration(spec.core.motion.ambient);
    return SizedBox(
      key: const Key('artifact-interactive-placeholder'),
      width: double.infinity,
      height: height,
      child: ColoredBox(
        color: spec.chatBackground,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            // A cached row can be several screens tall. Keep the message
            // near the title, within the reader's first viewport.
            constraints: const BoxConstraints(maxHeight: 320),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: spacing.sm),
              child: Semantics(
                liveRegion: true,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: RepaintBoundary(
                        child: _WritingPage(
                          accent: spec.workflowRunning,
                          ink: spec.primaryText,
                          paper: spec.paper,
                          duration: motion,
                        ),
                      ),
                    ),
                    SizedBox(height: spacing.md),
                    Text(
                      generating ? '正在编排页面' : '正在打开页面',
                      textAlign: TextAlign.center,
                      style: context.uiType(16,
                          color: spec.primaryText, weight: FontWeight.w600),
                    ),
                    if (generating) ...[
                      SizedBox(height: spacing.xs),
                      Text(
                        '复杂内容可能在生成完成后显示，可随时停止',
                        textAlign: TextAlign.center,
                        style: context.uiType(13, color: spec.secondaryText),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WritingPage extends StatefulWidget {
  const _WritingPage({
    required this.accent,
    required this.ink,
    required this.paper,
    required this.duration,
  });

  final Color accent;
  final Color ink;
  final Color paper;
  final Duration duration;

  @override
  State<_WritingPage> createState() => _WritingPageState();
}

class _WritingPageState extends State<_WritingPage>
    with SingleTickerProviderStateMixin {
  late final _cycle = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    _syncMotion();
  }

  @override
  void didUpdateWidget(_WritingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) _syncMotion();
  }

  void _syncMotion() {
    if (widget.duration == Duration.zero) {
      _cycle.value = .6;
    } else {
      _cycle.repeat(period: widget.duration);
    }
  }

  @override
  void dispose() {
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: const Size(112, 90),
        painter: _PagePainter(widget, _cycle),
      );
}

// Draw only the small illustration on each tick. The rest of the list and
// the WebView never participate in the animation.
class _PagePainter extends CustomPainter {
  _PagePainter(this.page, this.cycle) : super(repaint: cycle);

  final _WritingPage page;
  final Animation<double> cycle;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width / 112, size.height / 90);
    if (scale <= 0) return;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    final t = cycle.value;
    final paint = Paint()..strokeCap = StrokeCap.round;
    final sheet = RRect.fromLTRBR(-27, -35, 27, 35, const Radius.circular(7));
    canvas.save();
    canvas.translate(-6, 0);
    canvas.rotate(-.15);
    canvas.drawRRect(sheet, paint..color = page.accent.withValues(alpha: .16));
    canvas.restore();
    canvas.drawRRect(sheet, paint..color = page.paper);
    canvas.drawRRect(
        sheet,
        paint
          ..color = page.ink.withValues(alpha: .16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2);
    void line(double y, double end, Color color, double width) {
      paint
        ..color = color
        ..strokeWidth = width;
      canvas.drawLine(Offset(-16, y), Offset(end, y), paint);
    }

    line(-22, 1, page.accent, 3.5);
    // The nib follows the exact stroke endpoint, lifting between lines.
    const widths = [32.0, 32.0, 20.0];
    final progress = t * widths.length;
    final current = math.min(progress.floor(), widths.length - 1);
    final phase = progress - current;
    final write = Curves.easeInOut.transform((phase / .68).clamp(0.0, 1.0));
    final lift =
        Curves.easeInOut.transform(((phase - .68) / .32).clamp(0.0, 1.0));
    final last = current == widths.length - 1;
    for (var i = 0; i < widths.length; i++) {
      final y = -9.0 + i * 10;
      line(y, widths[i] - 16, page.ink.withValues(alpha: .08), 3);
      if (i <= current) {
        line(y, widths[i] * (i == current ? write : 1) - 16,
            page.ink.withValues(alpha: .38 * (last ? 1 - lift : 1)), 3);
      }
    }
    final x = widths[current] * write * (1 - lift) - 16;
    final y = -9.0 + current * 10 + (last ? -20 : 10) * lift;
    canvas.translate(x, y - 4 * math.sin(lift * math.pi));
    canvas.rotate(.65 + .07 * math.sin(t * math.pi * 2));
    canvas.translate(0, -4);
    paint
      ..color = page.paper
      ..strokeWidth = 12;
    canvas.drawLine(Offset.zero, const Offset(0, -31), paint);
    paint
      ..color = page.accent
      ..strokeWidth = 8;
    canvas.drawLine(const Offset(0, -4), const Offset(0, -31), paint);
    paint.style = PaintingStyle.fill;
    canvas.drawPath(
        Path()
          ..moveTo(-4, -4)
          ..lineTo(4, -4)
          ..lineTo(0, 4)
          ..close(),
        paint);
    paint
      ..color = page.paper
      ..strokeWidth = 1.5;
    canvas.drawLine(const Offset(-4, -26), const Offset(4, -26), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PagePainter oldDelegate) =>
      oldDelegate.page.accent != page.accent ||
      oldDelegate.page.ink != page.ink ||
      oldDelegate.page.paper != page.paper ||
      oldDelegate.cycle != cycle;
}
