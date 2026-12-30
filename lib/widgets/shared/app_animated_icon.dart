import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// A fixed icon slot. The surrounding button owns the hit target and label.
class AppAnimatedIcon extends StatefulWidget {
  const AppAnimatedIcon({
    super.key,
    required this.value,
    required this.child,
    this.size = 18,
  });

  /// Visual identity. Rebuilding the same action does not replay the entrance.
  final Object value;

  /// The current glyph, including any live progress indicator.
  final Widget child;

  /// Side length in logical pixels, independent of the button's touch target.
  final double size;

  @override
  State<AppAnimatedIcon> createState() => _AppAnimatedIconState();
}

class _AppAnimatedIconState extends State<AppAnimatedIcon>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(vsync: this, value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _progress.value = 1;
  }

  @override
  void didUpdateWidget(AppAnimatedIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value == oldWidget.value) return;
    final motion = context.appThemeSpec.core.motion;
    _progress.duration = context.motionDuration(motion.quick);
    _progress.forward(from: 0);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress.drive(
      CurveTween(curve: context.appThemeSpec.core.motion.easeOut),
    );
    // Retire the previous action immediately, including its ticker and semantics.
    // Keep the replacement legible from the first frame even during fast taps.
    return SizedBox.square(
      dimension: widget.size,
      child: FadeTransition(
        opacity: progress.drive(Tween(begin: .6, end: 1.0)),
        child: ScaleTransition(
          scale: progress.drive(Tween(begin: .8, end: 1.0)),
          child: widget.child,
        ),
      ),
    );
  }
}
