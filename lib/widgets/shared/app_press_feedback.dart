import 'dart:async';
import 'package:flutter/gestures.dart' show kPressTimeout, kTouchSlop;
import 'package:flutter/material.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// Local press feedback that appears on pointer down.
///
/// A [Listener] tracks the pointer outside the gesture arena, so the child's
/// own tap, long-press and drag handling stay unchanged and the feedback is
/// not delayed by scrollables or Material ink timing. A tint of the
/// foreground color is painted above the child within [shape], so opaque
/// discs, images or card fills inside the control cannot hide it. Standalone
/// buttons additionally scale; rows and cards pass `pressedScale: 1`.
/// Reduced motion removes the scale and switches the tint without fading.
///
/// Children that keep their own ink should disable its pressed layer with
/// [inklessOverlay] or a transparent `highlightColor` to avoid double tints.
class AppPressFeedback extends StatefulWidget {
  const AppPressFeedback({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.97,
    this.shape,
    this.tintColor,
    this.tintSize,
    this.tintInsets,
    this.longPressOnly = false,
  });

  /// Opacity of the pressed tint over the control's foreground color.
  static const double tintOpacity = .12;

  /// Opacity of hover and focus overlays kept on native ink.
  static const double hoverOpacity = .065;

  /// Button overlay that keeps hover and focus but leaves press to this
  /// widget.
  static WidgetStateProperty<Color?> inklessOverlay(Color foreground) =>
      WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.pressed)) return Colors.transparent;
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return foreground.withValues(alpha: hoverOpacity);
        }
        return null;
      });

  final Widget child;
  final bool enabled;

  /// Scale while pressed. Use 1 for rows, list items and cards.
  final double pressedScale;

  /// Outline of the tint. Defaults to the theme's control radius.
  final ShapeBorder? shape;

  /// Foreground color the tint derives from. Defaults to the primary text.
  final Color? tintColor;

  /// Centered visible extent of the control when it is smaller than its
  /// touch target, such as a 36px disc inside a 44px button.
  final Size? tintSize;

  /// Space between the touch target and the visible control, such as the
  /// vertical padding Material adds to reach a 48px target.
  final EdgeInsets? tintInsets;

  /// For targets whose only action is a long press, such as a message
  /// bubble. The tint waits for the press timeout so scrolling past the
  /// target does not flash it, and a plain tap shows nothing.
  final bool longPressOnly;

  @override
  State<AppPressFeedback> createState() => _AppPressFeedbackState();
}

class _AppPressFeedbackState extends State<AppPressFeedback>
    with SingleTickerProviderStateMixin {
  static int? _claimedPointer;
  static Duration? _claimedAt;

  late final AnimationController _tint = AnimationController(vsync: this);
  final Stopwatch _held = Stopwatch();
  Timer? _hold;
  int? _pointer;
  Offset? _down;

  @override
  void didUpdateWidget(AppPressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _clear(immediate: true);
  }

  @override
  void dispose() {
    _hold?.cancel();
    _tint.dispose();
    super.dispose();
  }

  Duration get _instant => context.appThemeSpec.core.motion.instant;

  void _press(PointerDownEvent event) {
    if (!mounted || !widget.enabled || _pointer != null) return;
    // Nested controls: the innermost enabled one owns the feedback.
    if (_claimedPointer == event.pointer && _claimedAt == event.timeStamp) {
      return;
    }
    _claimedPointer = event.pointer;
    _claimedAt = event.timeStamp;
    _hold?.cancel();
    _down = event.position;
    setState(() => _pointer = event.pointer);
    if (widget.longPressOnly) {
      _hold = Timer(kPressTimeout, _begin);
    } else {
      _begin();
    }
  }

  void _begin() {
    if (!mounted || _pointer == null) return;
    _held
      ..reset()
      ..start();
    if (MediaQuery.disableAnimationsOf(context)) {
      _tint.value = 1;
    } else {
      _tint.animateTo(1, duration: _instant, curve: Curves.linear);
    }
  }

  void _release(PointerEvent event) {
    // The hit-test path can outlive this state, such as a filtered row.
    if (!mounted || event.pointer != _pointer) return;
    if (!_held.isRunning) {
      // A delayed tint that never started.
      _clear(immediate: true);
      return;
    }
    // Keep a short tap visible for at least the press-in duration.
    final remaining = _instant - _held.elapsed;
    if (remaining > Duration.zero) {
      setState(() => _pointer = null);
      _hold = Timer(remaining, _fadeOut);
    } else {
      _clear();
    }
  }

  void _cancel(PointerEvent event) {
    if (mounted && event.pointer == _pointer) _clear(immediate: true);
  }

  void _clear({bool immediate = false}) {
    _hold?.cancel();
    _held
      ..stop()
      ..reset();
    if (_pointer != null && mounted) setState(() => _pointer = null);
    _pointer = null;
    if (immediate) {
      _tint.value = 0;
    } else {
      _fadeOut();
    }
  }

  void _fadeOut() {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _tint.value = 0;
      return;
    }
    final motion = context.appThemeSpec.core.motion;
    _tint.animateBack(0, duration: motion.quick, curve: motion.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final scales = !MediaQuery.disableAnimationsOf(context);
    final isActivePressed = widget.enabled && _pointer != null;
    final shape = widget.shape ??
        RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(spec.core.radius.md));
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _press,
      onPointerMove: (event) {
        if (!mounted || event.pointer != _pointer) return;
        // A drag can win the gesture arena without a pointer cancellation.
        // Release once the finger starts dragging or leaves the control.
        if ((event.position - _down!).distance > kTouchSlop ||
            !(Offset.zero & context.size!).contains(event.localPosition)) {
          _cancel(event);
        }
      },
      onPointerUp: _release,
      onPointerCancel: _cancel,
      child: AnimatedScale(
        scale: scales && isActivePressed ? widget.pressedScale : 1,
        duration: context
            .motionDuration(isActivePressed ? motion.instant : motion.quick),
        curve: motion.easeOut,
        child: CustomPaint(
          foregroundPainter: _TintPainter(
            progress: _tint,
            shape: shape,
            color: (widget.tintColor ?? spec.primaryText)
                .withValues(alpha: AppPressFeedback.tintOpacity),
            textDirection: Directionality.maybeOf(context),
            size: widget.tintSize,
            insets: widget.tintInsets,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class _TintPainter extends CustomPainter {
  _TintPainter({
    required this.progress,
    required this.shape,
    required this.color,
    required this.textDirection,
    this.size,
    this.insets,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final ShapeBorder shape;
  final Color color;
  final TextDirection? textDirection;
  final Size? size;
  final EdgeInsets? insets;

  @override
  void paint(Canvas canvas, Size bounds) {
    final t = progress.value;
    if (t <= 0) return;
    final rect = size == null
        ? insets?.deflateRect(Offset.zero & bounds) ?? Offset.zero & bounds
        : Rect.fromCenter(
            center: bounds.center(Offset.zero),
            width: size!.width,
            height: size!.height);
    canvas.drawPath(
      shape.getOuterPath(rect, textDirection: textDirection),
      Paint()..color = color.withValues(alpha: color.a * t),
    );
  }

  @override
  bool shouldRepaint(_TintPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.color != color ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.size != size ||
      oldDelegate.insets != insets ||
      oldDelegate.progress != progress;
}
