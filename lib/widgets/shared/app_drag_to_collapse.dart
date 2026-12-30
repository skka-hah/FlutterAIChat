import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// Builds a panel. Wrap just its header with [handle] so the body can scroll.
/// Use [collapse] for explicit dismissal and lock actions while [moving].
typedef AppDragToCollapseBuilder = Widget Function(
  BuildContext context,
  Widget Function(Widget child) handle,
  VoidCallback collapse,
  bool moving,
);

/// Direct downward manipulation and interruptible settling for an inline panel.
/// Give each new owner a distinct key so an old release cannot dismiss it.
class AppDragToCollapse extends StatefulWidget {
  const AppDragToCollapse({
    super.key,
    required this.builder,
    required this.onCollapsed,
  });

  /// Provides panel content and the region that can start a drag.
  final AppDragToCollapseBuilder builder;

  /// Removes the panel after its exit finishes, or immediately in reduced motion.
  final VoidCallback onCollapsed;

  @override
  State<AppDragToCollapse> createState() => _AppDragToCollapseState();
}

class _AppDragToCollapseState extends State<AppDragToCollapse>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(vsync: this);
  final _pointers = <int>{};
  int? _handlePointer;
  bool _moving = false;
  bool _reduced = false;
  bool _cancelled = false;
  double _target = 0;
  double _origin = 0;
  double _travel = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced && _progress.isAnimating) {
      // Finish the pending release exactly once even if preferences change.
      _progress.stop(canceled: false);
      _progress.value = _target;
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  double get _extent => context.size!.height.clamp(1.0, double.infinity);

  void _beginMotion() {
    // Absorbing new taps does not cancel an action another finger is already
    // holding. Cancel only those presses that started inside this panel.
    for (final pointer in _pointers) {
      if (pointer != _handlePointer) {
        WidgetsBinding.instance.cancelPointer(pointer);
      }
    }
    setState(() => _moving = true);
  }

  void _start(DragStartDetails details) {
    _cancelled = false;
    _target = 0;
    _origin = _progress.value;
    _travel = 0;
    _beginMotion();
  }

  void _update(DragUpdateDetails details) {
    _travel += details.delta.dy;
    if (!_reduced) _progress.value = _origin + _travel / _extent;
  }

  void _release(DragEndDetails details) {
    if (_cancelled) return _settle(false, 0);
    final velocity = details.primaryVelocity ?? 0;
    // A quick reversal overrides distance. A new grab measures its own travel.
    _settle(velocity.abs() > 300 ? velocity > 0 : _travel > 36, velocity);
  }

  void _settle(bool close, double velocity) {
    _target = close ? 1.0 : 0.0;
    void finish() {
      if (!mounted) return;
      if (close) {
        widget.onCollapsed();
      } else {
        _progress.value = 0;
        setState(() => _moving = false);
      }
    }

    if (_reduced || _progress.value == _target) return finish();
    if (!_moving) _beginMotion();
    // Position and velocity are fractions of this panel's height. Stopping the
    // ticker on another grab cancels the old future and its completion action.
    _progress
        .animateWith(SpringSimulation(
          context.appThemeSpec.core.motion.panelSpring,
          _progress.value,
          _target,
          velocity / _extent,
          snapToEnd: true,
          tolerance: const Tolerance(distance: .001, velocity: .01),
        ))
        .then<void>((_) => finish());
  }

  Widget _handle(Widget child) => Listener(
        // After the gesture arena resolves, Flutter reports a pointer cancel
        // as a drag end. It must never count as a release past the threshold.
        onPointerDown: (event) => _handlePointer = event.pointer,
        onPointerCancel: (event) {
          if (event.pointer == _handlePointer) _cancelled = true;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          dragStartBehavior: DragStartBehavior.down,
          onVerticalDragDown: (_) => _progress.stop(),
          onVerticalDragStart: _start,
          onVerticalDragUpdate: _update,
          onVerticalDragEnd: _release,
          onVerticalDragCancel: () {
            if (_moving) _settle(_target == 1 && !_cancelled, 0);
          },
          child: IgnorePointer(
            ignoring: _moving,
            child: ExcludeFocus(
              excluding: _moving,
              child: ExcludeSemantics(excluding: _moving, child: child),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _progress,
        builder: (context, child) {
          final progress = _progress.value;
          return FractionalTranslation(
            translation: Offset(0, progress),
            child: Opacity(
              opacity: 1 - const Interval(.65, 1).transform(progress),
              child: child,
            ),
          );
        },
        child: Listener(
          onPointerDown: (event) => _pointers.add(event.pointer),
          onPointerUp: (event) => _pointers.remove(event.pointer),
          onPointerCancel: (event) => _pointers.remove(event.pointer),
          child: widget.builder(
            context,
            _handle,
            () {
              if (!_moving) _settle(true, 0);
            },
            _moving,
          ),
        ),
      );
}
