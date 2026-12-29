import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme_spec.dart';

part 'action_art.dart';

/// The operation illustrated in a process header, preview or tool row.
enum ActionGlyph {
  process,
  thinking,
  writing,
  playback,
  webSearch,
  webpage,
  imageSearch,
  imageGeneration,
  history,
  folder,
  findFile,
  grep,
  read,
  write,
  edit,
  delete,
  question,
  artifactGuide,
  artifact,
  reminder,
  calendar,
  share,
  skill,
  tool,
}

/// Draws an operation at rest or animates its working parts in place.
class ActionMark extends StatelessWidget {
  const ActionMark({
    super.key,
    required this.glyph,
    required this.running,
    this.size = 18,
    this.color,
  });

  /// Operation whose active or resting illustration to draw.
  final ActionGlyph glyph;

  /// Only actively executing operations should move.
  final bool running;

  /// Side length in logical pixels.
  final double size;

  /// Optional status tint, otherwise follows the active palette.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final spec = theme.extension<AppThemeSpec>();
    final ink = color ??
        (running ? spec?.workflowRunning : spec?.secondaryText) ??
        theme.colorScheme.onSurfaceVariant;
    final motion = spec?.core.motion ?? AppMotion.base();
    final period = switch (glyph) {
      ActionGlyph.process || ActionGlyph.writing => motion.sweep,
      _ => motion.ambient,
    };
    final duration = running ? context.motionDuration(period) : Duration.zero;
    return SizedBox.square(
      dimension: size,
      child: duration == Duration.zero
          ? CustomPaint(painter: _ActionPainter(glyph, ink))
          : _MovingMark(glyph: glyph, ink: ink, period: duration),
    );
  }
}

/// Keeping the ticker here leaves history and reduced motion ticker-free.
class _MovingMark extends StatefulWidget {
  const _MovingMark({
    required this.glyph,
    required this.ink,
    required this.period,
  });

  final ActionGlyph glyph;
  final Color ink;
  final Duration period;

  @override
  State<_MovingMark> createState() => _MovingMarkState();
}

class _MovingMarkState extends State<_MovingMark>
    with SingleTickerProviderStateMixin {
  late final _cycle = AnimationController(vsync: this)
    ..repeat(period: widget.period);

  @override
  void didUpdateWidget(_MovingMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) _cycle.repeat(period: widget.period);
  }

  @override
  void dispose() {
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
            painter: _ActionPainter(widget.glyph, widget.ink, _cycle)),
      );
}

class _ActionPainter extends CustomPainter {
  _ActionPainter(this.glyph, this.ink, [this.cycle]) : super(repaint: cycle);

  final ActionGlyph glyph;
  final Color ink;
  final Animation<double>? cycle;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = size.shortestSide;
    if (edge <= 0) return;
    canvas.save();
    canvas.translate((size.width - edge) / 2, (size.height - edge) / 2);
    canvas.scale(edge / 24);
    _ActionArt(canvas, ink, cycle?.value).draw(glyph);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ActionPainter oldDelegate) =>
      glyph != oldDelegate.glyph ||
      ink != oldDelegate.ink ||
      cycle != oldDelegate.cycle;
}
