import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_theme_context.dart';

/// A compact visual vocabulary for work in progress. Drawing uses the full tile.
enum ChatActivity { thinking, tool, writing, drawing }

/// Paints only the indicator on each tick, without rebuilding the message.
class ChatActivityMark extends StatefulWidget {
  const ChatActivityMark({
    super.key,
    required this.activity,
    this.running = true,
    this.size = 18,
  });

  final ChatActivity activity;
  final bool running;
  final double size;

  @override
  State<ChatActivityMark> createState() => _ChatActivityMarkState();
}

class _ChatActivityMarkState extends State<ChatActivityMark>
    with SingleTickerProviderStateMixin {
  late final _cycle = AnimationController(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ChatActivityMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.running != oldWidget.running ||
        widget.activity != oldWidget.activity) {
      _sync();
    }
  }

  void _sync() {
    final motion = context.appThemeSpec.core.motion;
    final period = switch (widget.activity) {
      ChatActivity.thinking => motion.ambient,
      ChatActivity.drawing => motion.ambient * 2,
      ChatActivity.tool => motion.sweep,
      ChatActivity.writing => motion.pulse * 2,
    };
    if (!widget.running ||
        MediaQuery.disableAnimationsOf(context) ||
        period == Duration.zero) {
      _cycle.reset();
    } else if (!_cycle.isAnimating || _cycle.duration != period) {
      _cycle.duration = period;
      _cycle.repeat();
    }
  }

  @override
  void dispose() {
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _ActivityPainter(
          _cycle,
          widget.activity,
          spec.workflowRunning,
          spec.paper,
        ),
      ),
    );
  }
}

class _ActivityPainter extends CustomPainter {
  _ActivityPainter(this.cycle, this.activity, this.ink, this.paper)
      : super(repaint: cycle);

  final Animation<double> cycle;
  final ChatActivity activity;
  final Color ink;
  final Color paper;

  @override
  void paint(Canvas canvas, Size size) {
    final angle = cycle.value * math.pi * 2;
    final paint = Paint()..strokeCap = StrokeCap.round;
    final drawing = activity == ChatActivity.drawing;
    final extent =
        drawing ? math.min(42.0, size.shortestSide * .28) : size.shortestSide;
    if (drawing) {
      final bounds = Offset.zero & size;
      // A broad wash follows the flower. No implied percentage or progress ramp.
      final wash = RadialGradient(
        center: Alignment(.48 * math.sin(angle), .36 * math.cos(angle)),
        radius: .8,
        colors: [ink.withValues(alpha: .15), paper.withValues(alpha: .12)],
      );
      canvas.drawRect(bounds, Paint()..shader = wash.createShader(bounds));
    }
    final center = size.center(Offset.zero);
    canvas.save();
    canvas.translate(center.dx, center.dy - (drawing ? 14 : 0));
    if (activity == ChatActivity.tool || activity == ChatActivity.writing) {
      final bars = activity == ChatActivity.tool;
      final count = bars ? 4 : 3;
      final spacing = extent / count;
      paint.strokeWidth = spacing * (bars ? .58 : .68);
      for (var i = 0; i < count; i++) {
        final wave = (.5 + .5 * math.cos(angle - i * 1.25));
        final x = (i - (count - 1) / 2) * spacing;
        paint.color = ink.withValues(alpha: .46 + .54 * wave);
        if (bars) {
          final height = extent * (.05 + .26 * wave);
          canvas.drawLine(Offset(x, -height), Offset(x, height), paint);
        } else {
          canvas.drawCircle(Offset(x, extent * (.06 - .16 * wave * wave)),
              paint.strokeWidth / 2, paint);
        }
      }
    } else {
      // Ten round strokes open in sequence. All terms are periodic at the seam.
      final t = drawing ? angle * 2 : angle;
      canvas.rotate(.26 * math.sin(t));
      paint.strokeWidth = extent * .115;
      for (var i = 0; i < 10; i++) {
        final wave = .5 + .5 * math.cos(t - i * math.pi / 5);
        final radius = extent * (.35 + .09 * wave + .04 * math.sin(t));
        paint.color = ink.withValues(alpha: .56 + .44 * wave);
        canvas.drawLine(Offset(0, -extent * .15), Offset(0, -radius), paint);
        canvas.rotate(math.pi / 5);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ActivityPainter oldDelegate) =>
      activity != oldDelegate.activity ||
      cycle != oldDelegate.cycle ||
      ink != oldDelegate.ink ||
      paper != oldDelegate.paper;
}
