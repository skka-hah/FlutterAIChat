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
    this.entranceOffset = 0,
  }) : assert(entranceOffset >= 0 && entranceOffset < double.infinity);

  /// Provides panel content and the region that can start a drag.
  final AppDragToCollapseBuilder builder;

  /// Removes the panel after its exit finishes, or immediately in reduced motion.
  final VoidCallback onCollapsed;

  /// Initial downward offset in logical pixels. Entry plays only on mount and
  /// leaves actions available until a drag is recognized or dismissal starts.
  final double entranceOffset;

  @override
  State<AppDragToCollapse> createState() => _AppDragToCollapseState();
}

class _AppDragToCollapseState extends State<AppDragToCollapse>
    with SingleTickerProviderStateMixin {
  // A short entry can begin before layout. Use logical pixels throughout so
  // the first drag can take over at exactly the displayed position.
  late final _offset = AnimationController.unbounded(vsync: this);
  final _pointers = <int>{};
  int? _handlePointer;
  bool _moving = false;
  bool _didEnter = false;
  bool _reduced = false;
  bool _cancelled = false;
  double _target = 0;
  double _origin = 0;
  double _travel = 0;
  double _extent = double.infinity;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (!_didEnter) {
      _didEnter = true;
      if (!_reduced && widget.entranceOffset > 0) {
        _offset.value = widget.entranceOffset;
        _settle(false, 0);
      }
    }
    if (_reduced && _offset.isAnimating) {
      // Finish the pending release exactly once even if preferences change.
      _offset.stop(canceled: false);
      _offset.value = _target;
    } else if (_reduced && _offset.value != 0) {
      // A pointer may have paused the spring or already started dragging.
      // Dock visually while retaining the gesture's actual travel for release.
      _offset.value = 0;
    }
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  double get _position => _offset.value.clamp(0.0, _extent);

  void _beginMotion() {
    _extent = context.size!.height.clamp(1.0, double.infinity);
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
    _origin = _position;
    _travel = 0;
    _beginMotion();
  }

  void _update(DragUpdateDetails details) {
    _travel += details.delta.dy;
    if (!_reduced) _offset.value = (_origin + _travel).clamp(0.0, _extent);
  }

  void _release(DragEndDetails details) {
    if (_cancelled) return _settle(false, 0);
    final velocity = details.primaryVelocity ?? 0;
    // A quick reversal overrides distance. A new grab measures its own travel.
    _settle(velocity.abs() > 300 ? velocity > 0 : _travel > 36, velocity);
  }

  void _settle(bool close, double velocity) {
    if (close && !_moving) _beginMotion();
    _target = close ? _extent : 0;
    void finish() {
      if (!mounted || !_moving) return;
      if (close) {
        widget.onCollapsed();
      } else {
        _offset.value = 0;
        setState(() => _moving = false);
      }
    }

    if (_reduced || _position == _target) return finish();
    // Grabbing stops the ticker and cancels its pending completion action.
    _offset
        .animateWith(SpringSimulation(
          context.appThemeSpec.core.motion.panelSpring,
          _position,
          _target,
          velocity,
          snapToEnd: true,
          tolerance: const Tolerance(distance: .1, velocity: 1),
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
          onVerticalDragDown: (_) => _offset.stop(),
          onVerticalDragStart: _start,
          onVerticalDragUpdate: _update,
          onVerticalDragEnd: _release,
          onVerticalDragCancel: () {
            // A tap on the handle can pause entry without starting a drag.
            if (!_offset.isAnimating && (_moving || _position > 0)) {
              _settle(_target > 0 && !_cancelled, 0);
            }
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
        animation: _offset,
        builder: (context, child) {
          final position = _position;
          return Transform.translate(
            offset: Offset(0, position),
            child: Opacity(
              opacity: 1 - const Interval(.65, 1).transform(position / _extent),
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
