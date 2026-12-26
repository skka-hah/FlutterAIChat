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
  bool _pressed = false;

  void _setPressed(bool value) {
    if (!widget.enabled && value) {
      return;
    }
    if (_pressed != value) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final motion = context.appThemeSpec.core.motion;
    final isActivePressed = _pressed && widget.enabled;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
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
