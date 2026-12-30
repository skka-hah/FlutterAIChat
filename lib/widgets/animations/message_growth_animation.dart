import 'package:flutter/material.dart';

/// One entrance that keeps its child mounted when reduced motion takes over.
class MessageGrowthAnimation extends StatefulWidget {
  final Widget child;
  final Duration? duration;
  final Curve? curve;
  final double offsetY;
  final double beginScale;

  const MessageGrowthAnimation({
    super.key,
    required this.child,
    this.duration,
    this.curve,
    this.offsetY = 10,
    this.beginScale = 0.985,
  });

  @override
  State<MessageGrowthAnimation> createState() => _MessageGrowthAnimationState();
}

class _MessageGrowthAnimationState extends State<MessageGrowthAnimation>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: widget.duration ?? const Duration(milliseconds: 300),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _progress.value = 1;
    } else if (_progress.isDismissed) {
      _progress.forward();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _progress,
      builder: (context, child) {
        final value =
            (widget.curve ?? Curves.easeOutCubic).transform(_progress.value);
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, widget.offsetY * (1 - value)),
            child: Transform.scale(
              scale: widget.beginScale + ((1 - widget.beginScale) * value),
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}
