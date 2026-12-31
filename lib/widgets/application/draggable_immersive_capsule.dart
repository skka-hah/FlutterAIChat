import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_chat_icons.dart';
import '../shared/app_icon.dart';
import '../shared/app_menu.dart';
import '../shared/app_press_feedback.dart';

/// Docked geometry notification emitted when [DraggableImmersiveCapsule]
/// settles after initial layout, edge snap, or viewport resize/rotation.
typedef CapsuleDockChangedCallback = void Function(
  Rect capsuleRect,
  bool isTopRight,
);

/// Draggable, edge-snapping floating control capsule for immersive
/// applications.
///
/// Docks to the top-right safe area by default, follows direct manipulation at
/// 120 Hz via [Transform.translate] inside a [RepaintBoundary], snaps smoothly
/// to the nearest horizontal edge on release, and gently fades when idle.
class DraggableImmersiveCapsule<T extends Object> extends StatefulWidget {
  const DraggableImmersiveCapsule({
    super.key,
    required this.menuItems,
    required this.onMenuSelected,
    required this.onClose,
    this.menuTooltip = '更多操作',
    this.closeTooltip = '退出应用',
    this.enableIdleFade = true,
    this.idleFadeDelay = defaultIdleFadeDelay,
    this.onDockChanged,
  });

  /// Stable key preserved on the capsule surface for layout and widget tests.
  static const Key capsuleKey = Key('application-immersive-capsule');

  /// Default idle delay before dimming opacity.
  static const Duration defaultIdleFadeDelay = Duration(milliseconds: 3500);

  /// Target opacity once idle fade activates.
  static const double idleOpacity = 0.48;

  /// Maximum vertical offset from safe-top considered "top-right".
  static const double topRightMaxSafeTopOffset = 100.0;

  /// Actions shown in the anchored overflow menu.
  final List<AppMenuItem<T>> menuItems;

  /// Handler invoked when a menu action is selected. Null disables the menu.
  final ValueChanged<T>? onMenuSelected;

  /// Handler invoked when the close button is tapped.
  final VoidCallback onClose;

  /// Tooltip and semantic label for the overflow menu button.
  final String menuTooltip;

  /// Tooltip and semantic label for the close button.
  final String closeTooltip;

  /// Whether the capsule dims to [idleOpacity] after [idleFadeDelay].
  final bool enableIdleFade;

  /// Inactivity duration before idle fade activates.
  final Duration idleFadeDelay;

  /// Called once whenever the settled capsule bounds or top-right status
  /// changes (never per pan or snap frame).
  final CapsuleDockChangedCallback? onDockChanged;

  @override
  State<DraggableImmersiveCapsule<T>> createState() =>
      _DraggableImmersiveCapsuleState<T>();
}

class _DraggableImmersiveCapsuleState<T extends Object>
    extends State<DraggableImmersiveCapsule<T>>
    with SingleTickerProviderStateMixin {
  static const double _maxSnapVelocity = 1200.0;

  late final AnimationController _snapController;
  final ValueNotifier<Offset> _dragDeltaNotifier = ValueNotifier(Offset.zero);

  bool _dockedRight = true;
  double _verticalOffsetFromSafeTop = 0.0;

  _CapsuleBounds? _bounds;
  Offset _settledOffset = Offset.zero;

  bool _dragging = false;
  bool _snapping = false;
  bool _snapPaused = false;
  bool _snapTargetDockedRight = true;
  double _snapTargetY = 0.0;
  int _snapToken = 0;

  bool _menuOpen = false;
  int _activePointers = 0;
  bool _isIdleFaded = false;
  Timer? _idleTimer;

  bool _dockNotificationScheduled = false;
  Rect? _lastReportedRect;
  bool? _lastReportedIsTopRight;

  @override
  void initState() {
    super.initState();
    _snapController = AnimationController.unbounded(vsync: this)
      ..addListener(_onSnapTick);
    _restartIdleTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _snapping) {
      _snapToken++;
      _snapController.stop(canceled: false);
      _snapping = false;
      _commitSnap(_snapTargetDockedRight, _snapTargetY);
    }
  }

  @override
  void didUpdateWidget(DraggableImmersiveCapsule<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enableIdleFade) {
      _idleTimer?.cancel();
      _idleTimer = null;
      if (_isIdleFaded) {
        _isIdleFaded = false;
      }
    } else if (!oldWidget.enableIdleFade ||
        oldWidget.idleFadeDelay != widget.idleFadeDelay) {
      if (!_isIdleFaded) {
        _restartIdleTimer();
      }
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _snapController.dispose();
    _dragDeltaNotifier.dispose();
    super.dispose();
  }

  Offset get _currentVisualOffset => _settledOffset + _dragDeltaNotifier.value;

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (!widget.enableIdleFade ||
        _dragging ||
        _menuOpen ||
        _activePointers > 0) {
      return;
    }
    _idleTimer = Timer(widget.idleFadeDelay, () {
      if (!mounted ||
          !widget.enableIdleFade ||
          _dragging ||
          _menuOpen ||
          _activePointers > 0) {
        return;
      }
      setState(() => _isIdleFaded = true);
    });
  }

  void _wakeFromIdle({bool restartTimer = true}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_isIdleFaded && mounted) {
      setState(() => _isIdleFaded = false);
    }
    if (restartTimer) {
      _restartIdleTimer();
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    _activePointers++;
    _wakeFromIdle(restartTimer: false);
  }

  void _handlePointerEnd(PointerEvent event) {
    _activePointers = math.max(0, _activePointers - 1);
    if (_activePointers == 0) {
      _restartIdleTimer();
    }
  }

  void _handleLayoutResolved(_CapsuleBounds bounds, Offset settled) {
    final previousViewport = _bounds?.viewportSize;
    final previousPadding = _bounds?.safePadding;
    final previousCapsuleSize = _bounds?.capsuleSize;
    final geometryChanged = previousViewport != bounds.viewportSize ||
        previousPadding != bounds.safePadding ||
        previousCapsuleSize != bounds.capsuleSize;

    _bounds = bounds;
    _settledOffset = settled;

    if (geometryChanged && _snapping) {
      // Viewport resized mid-snap: settle cleanly into the new clamped bounds
      // on the next frame instead of animating against stale coordinates.
      _scheduleSnapReclamp();
      return;
    }

    if (!_dragging && !_snapping) {
      _scheduleDockNotification();
    }
  }

  void _scheduleSnapReclamp() {
    if (_dockNotificationScheduled) return;
    _dockNotificationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dockNotificationScheduled = false;
      if (!mounted) return;
      final bounds = _bounds;
      if (bounds == null) return;
      if (_snapping) {
        _snapToken++;
        _snapController.stop(canceled: false);
        _snapping = false;
        _commitSnap(
          _snapTargetDockedRight,
          _snapTargetY.clamp(bounds.minY, bounds.maxY),
        );
      } else if (!_dragging) {
        _emitDockIfChanged();
      }
    });
  }

  void _scheduleDockNotification() {
    if (_dockNotificationScheduled) return;
    _dockNotificationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dockNotificationScheduled = false;
      if (!mounted || _dragging || _snapping) return;
      _emitDockIfChanged();
    });
  }

  void _emitDockIfChanged() {
    final bounds = _bounds;
    final callback = widget.onDockChanged;
    if (bounds == null || callback == null) return;
    final rect = _settledOffset & bounds.capsuleSize;
    final isTopRight = bounds.isTopRightFor(
      _settledOffset,
      dockedRight: _dockedRight,
    );
    if (_sameRect(_lastReportedRect, rect) &&
        _lastReportedIsTopRight == isTopRight) {
      return;
    }
    _lastReportedRect = rect;
    _lastReportedIsTopRight = isTopRight;
    callback(rect, isTopRight);
  }

  static bool _sameRect(Rect? a, Rect b) {
    if (a == null) return false;
    return (a.left - b.left).abs() < 0.01 &&
        (a.top - b.top).abs() < 0.01 &&
        (a.right - b.right).abs() < 0.01 &&
        (a.bottom - b.bottom).abs() < 0.01;
  }

  void _handlePanDown(DragDownDetails details) {
    _wakeFromIdle(restartTimer: false);
    if (_snapping) {
      _snapToken++;
      _snapController.stop();
      _snapping = false;
      _snapPaused = true;
    }
  }

  void _handlePanStart(DragStartDetails details) {
    _snapToken++;
    if (_snapController.isAnimating) {
      _snapController.stop();
    }
    _snapping = false;
    _snapPaused = false;
    _dragging = true;
    _wakeFromIdle(restartTimer: false);
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    final bounds = _bounds;
    if (bounds == null) return;
    final next = bounds.clamp(_currentVisualOffset + details.delta);
    _dragDeltaNotifier.value = next - _settledOffset;
  }

  void _handlePanEnd(DragEndDetails details) {
    if (!_dragging && !_snapPaused) return;
    _dragging = false;
    _snapPaused = false;
    _snapToNearestEdge(velocityX: details.velocity.pixelsPerSecond.dx);
    _restartIdleTimer();
  }

  void _handlePanCancel() {
    if (!_dragging && !_snapPaused) return;
    _dragging = false;
    _snapPaused = false;
    _snapToNearestEdge(velocityX: 0);
    _restartIdleTimer();
  }

  void _snapToNearestEdge({required double velocityX}) {
    final bounds = _bounds;
    if (bounds == null) return;
    final current = bounds.clamp(_currentVisualOffset);
    final distanceToLeft = (current.dx - bounds.minX).abs();
    final distanceToRight = (bounds.maxX - current.dx).abs();
    final nextDockedRight = distanceToRight <= distanceToLeft;
    final targetX = nextDockedRight ? bounds.maxX : bounds.minX;
    final targetY = current.dy.clamp(bounds.minY, bounds.maxY);

    final reduced = MediaQuery.disableAnimationsOf(context);
    final motion = context.appThemeSpec.core.motion;
    final motionDuration = context.motionDuration(motion.standard);
    if (reduced ||
        motionDuration == Duration.zero ||
        ((current.dx - targetX).abs() < 0.5 &&
            (current.dy - targetY).abs() < 0.5)) {
      _commitSnap(nextDockedRight, targetY);
      return;
    }

    _snapping = true;
    _snapTargetDockedRight = nextDockedRight;
    _snapTargetY = targetY;
    final token = ++_snapToken;

    final clampedVx =
        velocityX.clamp(-_maxSnapVelocity, _maxSnapVelocity).toDouble();
    final simulation = SpringSimulation(
      motion.panelSpring,
      current.dx,
      targetX,
      clampedVx,
      snapToEnd: true,
      tolerance: const Tolerance(distance: 0.25, velocity: 1.0),
    );
    _snapController.animateWith(simulation).then<void>((_) {
      if (!mounted || token != _snapToken) return;
      _snapping = false;
      _commitSnap(nextDockedRight, targetY);
    });
  }

  void _onSnapTick() {
    final bounds = _bounds;
    if (bounds == null || !_snapping) return;
    final clampedX = _snapController.value.clamp(bounds.minX, bounds.maxX);
    _dragDeltaNotifier.value =
        Offset(clampedX, _snapTargetY) - _settledOffset;
  }

  void _commitSnap(bool nextDockedRight, double targetY) {
    final bounds = _bounds;
    if (bounds == null) return;
    final clampedY = targetY.clamp(bounds.minY, bounds.maxY);
    final nextVerticalOffset = math.max(0.0, clampedY - bounds.minY);
    final nextSettled = bounds.settledPosition(
      dockedRight: nextDockedRight,
      verticalOffsetFromSafeTop: nextVerticalOffset,
    );

    final layoutChanged = _dockedRight != nextDockedRight ||
        (_verticalOffsetFromSafeTop - nextVerticalOffset).abs() >= 0.01;

    _dockedRight = nextDockedRight;
    _verticalOffsetFromSafeTop = nextVerticalOffset;
    _settledOffset = nextSettled;
    _dragDeltaNotifier.value = Offset.zero;

    if (layoutChanged && mounted) {
      setState(() {});
    }
    _emitDockIfChanged();
  }

  Future<void> _openMenu(BuildContext buttonContext) async {
    if (_dragging || _menuOpen) return;
    final onSelected = widget.onMenuSelected;
    if (onSelected == null || widget.menuItems.isEmpty) return;

    setState(() => _menuOpen = true);
    _wakeFromIdle(restartTimer: false);
    try {
      final value = await showAppMenu<T>(
        context: buttonContext,
        semanticLabel: widget.menuTooltip,
        items: widget.menuItems,
        alignEnd: _dockedRight,
      );
      if (mounted && value != null && widget.onMenuSelected != null) {
        widget.onMenuSelected!.call(value);
      }
    } finally {
      if (mounted) {
        setState(() => _menuOpen = false);
        _restartIdleTimer();
      }
    }
  }

  void _handleClosePressed() {
    if (_dragging) return;
    _wakeFromIdle();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final motion = spec.core.motion;
    final spacing = spec.core.spacing;
    final safePadding = MediaQuery.paddingOf(context);
    final menuEnabled =
        widget.onMenuSelected != null && widget.menuItems.isNotEmpty;

    final capsuleSurface = RepaintBoundary(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handlePointerDown,
        onPointerUp: _handlePointerEnd,
        onPointerCancel: _handlePointerEnd,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onPanDown: _handlePanDown,
          onPanStart: _handlePanStart,
          onPanUpdate: _handlePanUpdate,
          onPanEnd: _handlePanEnd,
          onPanCancel: _handlePanCancel,
          child: Material(
            key: DraggableImmersiveCapsule.capsuleKey,
            color: spec.paper.withValues(alpha: 0.86),
            shape: StadiumBorder(
              side: BorderSide(
                color: spec.divider,
                width: spec.core.stroke.thin,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: EdgeInsetsDirectional.only(start: spacing.xs),
                  child: ExcludeSemantics(
                    child: AppIcon(
                      LucideIcons.gripVertical,
                      size: AppIconSize.xs,
                      color: spec.semantic.text.tertiary.withValues(alpha: 0.72),
                    ),
                  ),
                ),
                Builder(
                  builder: (buttonContext) => Tooltip(
                    message: widget.menuTooltip,
                    excludeFromSemantics: true,
                    child: Semantics(
                      expanded: _menuOpen,
                      button: true,
                      label: widget.menuTooltip,
                      child: AppPressFeedback(
                        enabled: menuEnabled,
                        shape: const CircleBorder(),
                        tintColor: spec.primaryText,
                        child: IconButton(
                          onPressed: menuEnabled
                              ? () => _openMenu(buttonContext)
                              : null,
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(44),
                          ).copyWith(
                            overlayColor: AppPressFeedback.inklessOverlay(
                              spec.primaryText,
                            ),
                          ),
                          icon: AppIcon(
                            AppChatIcon.more.icon,
                            size: AppChatIcon.more.size,
                            optical: AppChatIcon.more.optical,
                            color: menuEnabled
                                ? spec.primaryText
                                : spec.semantic.text.tertiary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: spec.core.stroke.thin,
                  height: 18,
                  color: spec.divider,
                ),
                Tooltip(
                  message: widget.closeTooltip,
                  excludeFromSemantics: true,
                  child: Semantics(
                    button: true,
                    label: widget.closeTooltip,
                    child: AppPressFeedback(
                      shape: const CircleBorder(),
                      tintColor: spec.primaryText,
                      child: IconButton(
                        onPressed: _handleClosePressed,
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(44),
                        ).copyWith(
                          overlayColor: AppPressFeedback.inklessOverlay(
                            spec.primaryText,
                          ),
                        ),
                        icon: AppIcon(
                          LucideIcons.x,
                          size: AppIconSize.md,
                          color: spec.primaryText,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final suppressFade = MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final effectiveFaded = _isIdleFaded && !suppressFade;
    final fadeDuration = context.motionDuration(
      effectiveFaded ? motion.emphasized : motion.instant,
    );
    final fadeCurve = effectiveFaded ? motion.easeInOut : motion.easeOut;

    return CustomSingleChildLayout(
      delegate: _CapsuleLayoutDelegate(
        safePadding: safePadding,
        inset: spacing.sm,
        dockedRight: _dockedRight,
        verticalOffsetFromSafeTop: _verticalOffsetFromSafeTop,
        onLayoutResolved: _handleLayoutResolved,
      ),
      child: ValueListenableBuilder<Offset>(
        valueListenable: _dragDeltaNotifier,
        builder: (_, delta, child) => Transform.translate(
          offset: delta,
          child: child,
        ),
        child: AnimatedOpacity(
          opacity: effectiveFaded
              ? DraggableImmersiveCapsule.idleOpacity
              : 1.0,
          duration: fadeDuration,
          curve: fadeCurve,
          child: capsuleSurface,
        ),
      ),
    );
  }
}

class _CapsuleBounds {
  const _CapsuleBounds({
    required this.viewportSize,
    required this.capsuleSize,
    required this.safePadding,
    required this.inset,
  });

  final Size viewportSize;
  final Size capsuleSize;
  final EdgeInsets safePadding;
  final double inset;

  double get minX => safePadding.left + inset;
  double get maxX => math.max(
        minX,
        viewportSize.width - safePadding.right - inset - capsuleSize.width,
      );
  double get minY => safePadding.top + inset;
  double get maxY => math.max(
        minY,
        viewportSize.height - safePadding.bottom - inset - capsuleSize.height,
      );

  Offset clamp(Offset offset) => Offset(
        offset.dx.clamp(minX, maxX),
        offset.dy.clamp(minY, maxY),
      );

  Offset settledPosition({
    required bool dockedRight,
    required double verticalOffsetFromSafeTop,
  }) {
    final x = dockedRight ? maxX : minX;
    final y = (minY + verticalOffsetFromSafeTop).clamp(minY, maxY);
    return Offset(x, y);
  }

  bool isTopRightFor(Offset topLeft, {required bool dockedRight}) {
    return dockedRight &&
        (topLeft.dy - safePadding.top) <=
            DraggableImmersiveCapsule.topRightMaxSafeTopOffset;
  }
}

class _CapsuleLayoutDelegate extends SingleChildLayoutDelegate {
  _CapsuleLayoutDelegate({
    required this.safePadding,
    required this.inset,
    required this.dockedRight,
    required this.verticalOffsetFromSafeTop,
    required this.onLayoutResolved,
  });

  final EdgeInsets safePadding;
  final double inset;
  final bool dockedRight;
  final double verticalOffsetFromSafeTop;
  final void Function(_CapsuleBounds bounds, Offset settledOffset)
      onLayoutResolved;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return constraints.loosen();
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final bounds = _CapsuleBounds(
      viewportSize: size,
      capsuleSize: childSize,
      safePadding: safePadding,
      inset: inset,
    );
    final settled = bounds.settledPosition(
      dockedRight: dockedRight,
      verticalOffsetFromSafeTop: verticalOffsetFromSafeTop,
    );
    onLayoutResolved(bounds, settled);
    return settled;
  }

  @override
  bool shouldRelayout(_CapsuleLayoutDelegate oldDelegate) {
    return safePadding != oldDelegate.safePadding ||
        inset != oldDelegate.inset ||
        dockedRight != oldDelegate.dockedRight ||
        verticalOffsetFromSafeTop != oldDelegate.verticalOffsetFromSafeTop;
  }
}
