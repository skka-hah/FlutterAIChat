import 'package:flutter/material.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// 按压缩放反馈包装：用 [Listener] 监听指针按下/抬起，不参与手势竞技，
/// 因此不会干扰子组件（FilledButton / GestureDetector 等）的原有点击逻辑。
class AppPressFeedback extends StatefulWidget {
  const AppPressFeedback({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.97,
  });

  final Widget child;
  final bool enabled;
  final double pressedScale;

  @override
  State<AppPressFeedback> createState() => _AppPressFeedbackState();
}

class _AppPressFeedbackState extends State<AppPressFeedback> {
  int? _pointer;

  @override
  void didUpdateWidget(AppPressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _pointer = null;
  }

  void _release(PointerEvent event) {
    if (event.pointer == _pointer) setState(() => _pointer = null);
  }

  @override
  Widget build(BuildContext context) {
    final motion = context.appThemeSpec.core.motion;
    final enabled = widget.enabled && !MediaQuery.disableAnimationsOf(context);
    final isActivePressed = enabled && _pointer != null;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (enabled && _pointer == null) {
          setState(() => _pointer = event.pointer);
        }
      },
      onPointerMove: (event) {
        if (event.pointer != _pointer) return;
        // A drag can win the gesture arena without a pointer cancellation.
        // Release the visual press as soon as the finger leaves the control.
        if (!(Offset.zero & context.size!).contains(event.localPosition)) {
          _release(event);
        }
      },
      onPointerUp: _release,
      onPointerCancel: _release,
      child: AnimatedScale(
        scale: isActivePressed ? widget.pressedScale : 1,
        duration: context
            .motionDuration(isActivePressed ? motion.instant : motion.quick),
        curve: motion.easeOut,
        child: widget.child,
      ),
    );
  }
}
