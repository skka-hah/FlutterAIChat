import 'dart:async';

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';

import '../theme/answer_ui_theme.dart';

/// Pointer-down local press feedback matching Apple HIG / project guidelines.
///
/// Draws a 12% foreground tint on top of opaque content with zero Material ink
/// delay. Standalone buttons scale slightly (`pressedScale: 0.97`); rows and
/// cards use `pressedScale: 1.0`. Respects reduced motion.
class UiPressable extends StatefulWidget {
  const UiPressable({
    super.key,
    required this.child,
    this.onTap,
    this.enabled = true,
    this.pressedScale = 1.0,
    this.borderRadius,
    this.tintColor,
    this.semanticLabel,
    this.selected,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool enabled;
  final double pressedScale;
  final BorderRadius? borderRadius;
  final Color? tintColor;
  final String? semanticLabel;
  final bool? selected;

  @override
  State<UiPressable> createState() => _UiPressableState();
}

class _UiPressableState extends State<UiPressable>
    with SingleTickerProviderStateMixin {
  static int? _claimedPointer;
  static Duration? _claimedAt;

  late final AnimationController _tint = AnimationController(vsync: this);
  final Stopwatch _held = Stopwatch();
  Timer? _holdTimer;
  int? _pointer;
  Offset? _downPos;
  bool _hovered = false;
  bool _focused = false;

  bool get _interactive => widget.enabled && widget.onTap != null;

  @override
  void didUpdateWidget(UiPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_interactive) _clear(immediate: true);
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _tint.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (!mounted || !_interactive || _pointer != null) return;
    if (_claimedPointer == e.pointer && _claimedAt == e.timeStamp) {
      return;
    }
    _claimedPointer = e.pointer;
    _claimedAt = e.timeStamp;
    _holdTimer?.cancel();
    _pointer = e.pointer;
    _downPos = e.position;
    _held
      ..reset()
      ..start();
    setState(() {});
    final theme = AnswerUiTheme.of(context);
    if (MediaQuery.disableAnimationsOf(context)) {
      _tint.value = 1;
    } else {
      _tint.animateTo(1, duration: theme.motionInstant, curve: Curves.linear);
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!mounted || e.pointer != _pointer) return;
    final size = context.size;
    if ((e.position - _downPos!).distance > kTouchSlop ||
        (size != null && !(Offset.zero & size).contains(e.localPosition))) {
      _clear(immediate: true);
    }
  }

  void _onUp(PointerUpEvent e) {
    if (!mounted || e.pointer != _pointer) return;
    final theme = AnswerUiTheme.of(context);
    final remaining = theme.motionInstant - _held.elapsed;
    setState(() => _pointer = null);
    if (remaining > Duration.zero) {
      _holdTimer = Timer(remaining, _fadeOut);
    } else {
      _fadeOut();
    }
  }

  void _onCancel(PointerCancelEvent e) {
    if (mounted && e.pointer == _pointer) _clear(immediate: true);
  }

  void _clear({bool immediate = false}) {
    _holdTimer?.cancel();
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
    final theme = AnswerUiTheme.of(context);
    if (MediaQuery.disableAnimationsOf(context)) {
      _tint.value = 0;
    } else {
      _tint.animateBack(0, duration: theme.motionQuick, curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = AnswerUiTheme.of(context);
    final radius = widget.borderRadius ?? BorderRadius.circular(theme.radiusMd);
    final shape = RoundedRectangleBorder(borderRadius: radius);
    final isPressed = _interactive && _pointer != null;
    final scales = !MediaQuery.disableAnimationsOf(context);

    Widget result = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onCancel,
      child: AnimatedScale(
        scale: scales && isPressed ? widget.pressedScale : 1.0,
        duration: theme.motion(
          context,
          isPressed ? theme.motionInstant : theme.motionQuick,
        ),
        curve: Curves.easeOut,
        child: CustomPaint(
          foregroundPainter: _UiTintPainter(
            progress: _tint,
            shape: shape,
            color: (widget.tintColor ?? theme.textPrimary)
                .withValues(alpha: 0.12),
            hoverColor: (_hovered || _focused)
                ? (widget.tintColor ?? theme.textPrimary)
                    .withValues(alpha: 0.065)
                : null,
            focusBorderColor: _focused ? theme.accent : null,
            textDirection: Directionality.maybeOf(context),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              onHover: _interactive
                  ? (v) {
                      if (_hovered != v) setState(() => _hovered = v);
                    }
                  : null,
              onFocusChange: _interactive
                  ? (v) {
                      if (_focused != v) setState(() => _focused = v);
                    }
                  : null,
              onTap: _interactive ? widget.onTap : null,
              child: widget.child,
            ),
          ),
        ),
      ),
    );

    if (widget.semanticLabel != null || widget.selected != null) {
      result = Semantics(
        button: _interactive,
        label: widget.semanticLabel,
        selected: widget.selected,
        enabled: _interactive,
        excludeSemantics: widget.semanticLabel != null,
        onTap: widget.semanticLabel != null && _interactive ? widget.onTap : null,
        child: result,
      );
    }
    return result;
  }
}

class _UiTintPainter extends CustomPainter {
  _UiTintPainter({
    required this.progress,
    required this.shape,
    required this.color,
    required this.textDirection,
    this.hoverColor,
    this.focusBorderColor,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final ShapeBorder shape;
  final Color color;
  final Color? hoverColor;
  final Color? focusBorderColor;
  final TextDirection? textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = shape.getOuterPath(rect, textDirection: textDirection);
    if (hoverColor != null) {
      canvas.drawPath(path, Paint()..color = hoverColor!);
    }
    final t = progress.value;
    if (t > 0) {
      canvas.drawPath(
        path,
        Paint()..color = color.withValues(alpha: color.a * t),
      );
    }
    if (focusBorderColor != null) {
      canvas.drawPath(
        path,
        Paint()
          ..color = focusBorderColor!
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(_UiTintPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.color != color ||
      oldDelegate.hoverColor != hoverColor ||
      oldDelegate.focusBorderColor != focusBorderColor ||
      oldDelegate.progress != progress;
}

/// Marks that descendants are already inside a bordered paper container so
/// nested controls (`Slider`, `Toggle`, `NumberInput`) avoid double-card borders.
class UiSurfaceScope extends InheritedWidget {
  const UiSurfaceScope({
    super.key,
    required this.insideCard,
    required super.child,
  });

  final bool insideCard;

  static bool isInsideCard(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<UiSurfaceScope>()
          ?.insideCard ??
      false;

  @override
  bool updateShouldNotify(UiSurfaceScope oldWidget) =>
      insideCard != oldWidget.insideCard;
}

/// Clean flat surface container without heavy shadows or nested-card clutter.
class UiSurfaceBox extends StatelessWidget {
  const UiSurfaceBox({
    super.key,
    required this.child,
    this.surface = 'paper',
    this.tone = 'default',
    this.padding = EdgeInsets.zero,
    this.borderRadius,
  });

  final Widget child;
  /// `paper` | `plain` | `subtle` | `tinted` | `outlined`.
  final String surface;
  final String tone;
  final EdgeInsetsGeometry padding;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = AnswerUiTheme.of(context);
    final radius = borderRadius ?? BorderRadius.circular(theme.radiusLg);

    if (surface == 'plain') {
      return Padding(padding: padding, child: child);
    }

    // Automatically prevent double-card borders and doubled outer padding
    // whenever a paper component is nested inside an enclosing Card or Box.
    final nestedInCard = UiSurfaceScope.isInsideCard(context);
    if (nestedInCard && surface == 'paper') {
      return child;
    }

    final Color bg = switch (surface) {
      'subtle' => theme.surfaceSubtle,
      'tinted' => theme.toneTintSurface(tone),
      'outlined' => theme.paper,
      _ => theme.paper,
    };

    final Color? borderColor = switch (surface) {
      'subtle' => tone == 'default' ? null : theme.toneBorder(tone),
      'tinted' => null,
      'outlined' => theme.border,
      _ => tone == 'default' ? theme.subtleBorder : theme.toneBorder(tone),
    };

    final content = ClipRRect(
      borderRadius: radius,
      child: Padding(padding: padding, child: child),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: radius,
        border: borderColor != null ? Border.all(color: borderColor) : null,
      ),
      child: surface == 'paper' || surface == 'outlined'
          ? UiSurfaceScope(insideCard: true, child: content)
          : content,
    );
  }
}

/// Shared Tabs / Segmented control inspired by shadcn/ui.
///
/// Automatically stacks vertically on very narrow screens or large system text
/// scales so labels never clip or collide.
class UiChoiceBar<T> extends StatelessWidget {
  const UiChoiceBar({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.tabs = false,
  });

  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;
  final bool tabs;

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();
    final theme = AnswerUiTheme.of(context);
    final duration = theme.motion(context, theme.motionQuick);
    final radius = BorderRadius.circular(theme.radiusSm);
    final activeIndex = options.indexWhere((o) => o.$1 == value);

    Widget item(int i, {bool stacked = false}) {
      final (key, label) = options[i];
      final active = i == activeIndex;
      return UiPressable(
        borderRadius: radius,
        selected: active,
        onTap: () => onChanged(key),
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(
            horizontal: theme.spacingSm,
            vertical: theme.spacingXs,
          ),
          decoration: BoxDecoration(
            borderRadius: tabs && !stacked ? BorderRadius.zero : radius,
            color: active
                ? (tabs
                    ? (stacked ? theme.surfaceSubtle : Colors.transparent)
                    : theme.paper)
                : Colors.transparent,
            border: tabs && active && !stacked
                ? Border(
                    bottom: BorderSide(color: theme.textPrimary, width: 2),
                  )
                : (!tabs && active
                    ? Border.all(color: theme.subtleBorder)
                    : null),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: theme.uiStyle(
              14,
              weight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? theme.textPrimary : theme.textSecondary,
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final minPerItem = MediaQuery.textScalerOf(context).scale(72);
        final useColumn = !constraints.hasBoundedWidth ||
            constraints.maxWidth < options.length * minPerItem;

        final inner = useColumn
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < options.length; i++)
                    item(i, stacked: true),
                ],
              )
            : Row(
                children: [
                  for (var i = 0; i < options.length; i++)
                    Expanded(child: item(i)),
                ],
              );

        return DecoratedBox(
          decoration: tabs
              ? BoxDecoration(
                  border: Border(bottom: BorderSide(color: theme.subtleBorder)),
                )
              : BoxDecoration(
                  color: theme.surfaceSubtle,
                  borderRadius: BorderRadius.circular(theme.radiusMd),
                ),
          child: Padding(
            padding: tabs ? EdgeInsets.zero : EdgeInsets.all(theme.spacingXs),
            child: inner,
          ),
        );
      },
    );
  }
}

/// Subtle one-shot fade-in only for nodes first mounted during streaming.
class UiNodeEntrance extends StatefulWidget {
  const UiNodeEntrance({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  @override
  State<UiNodeEntrance> createState() => _UiNodeEntranceState();
}

class _UiNodeEntranceState extends State<UiNodeEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    value: widget.animate ? 0 : 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final theme = AnswerUiTheme.of(context);
    final dur = theme.motion(context, theme.motionQuick);
    if (widget.animate && dur > Duration.zero) {
      _ctrl.duration = dur;
      _ctrl.forward(from: 0);
    } else {
      _ctrl.value = 1;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _ctrl.drive(CurveTween(curve: Curves.easeOut)),
        child: widget.child,
      );
}

/// Offline semantic icon mapper bridging common Lucide/semantic names to Flutter icons.
IconData resolveUiIcon(String name) {
  final key = name.trim().toLowerCase().replaceAll('_', '-');
  return switch (key) {
    'check' || 'check-circle' || 'done' => Icons.check_circle_outline_rounded,
    'alert' || 'alert-triangle' || 'warning' => Icons.warning_amber_rounded,
    'info' || 'help' || 'tip' || 'lightbulb' => Icons.lightbulb_outline_rounded,
    'error' || 'x' || 'x-circle' || 'danger' => Icons.error_outline_rounded,
    'star' || 'sparkles' => Icons.auto_awesome_outlined,
    'copy' => Icons.content_copy_rounded,
    'send' || 'arrow-right' || 'chat' => Icons.arrow_forward_rounded,
    'calendar' || 'clock' || 'time' => Icons.schedule_rounded,
    'map' || 'map-pin' || 'location' || 'pin' => Icons.place_outlined,
    'navigation' || 'navigate' || 'directions' => Icons.near_me_outlined,
    'compass' => Icons.explore_outlined,
    'route' => Icons.alt_route_rounded,
    'locate' || 'locate-fixed' || 'crosshair' => Icons.my_location_rounded,
    'phone' || 'call' || 'tel' => Icons.phone_outlined,
    'mail' || 'email' => Icons.mail_outline_rounded,
    'sms' || 'message' => Icons.sms_outlined,
    'timer' => Icons.timer_outlined,
    'walk' || 'walking' || 'footprints' => Icons.directions_walk_rounded,
    'transit' || 'bus' => Icons.directions_transit_outlined,
    'bike' || 'cycling' => Icons.directions_bike_rounded,
    'external-link' || 'open' => Icons.open_in_new_rounded,
    'coffee' || 'cup' => Icons.coffee_outlined,
    'dollar' || 'wallet' || 'coins' || 'money' => Icons.payments_outlined,
    'chart' || 'bar-chart' || 'trending-up' => Icons.trending_up_rounded,
    'trending-down' => Icons.trending_down_rounded,
    'list' || 'checklist' => Icons.checklist_rounded,
    'book' || 'graduation-cap' || 'study' => Icons.menu_book_outlined,
    'bag' || 'backpack' || 'shopping-bag' => Icons.backpack_outlined,
    'sun' || 'weather' => Icons.wb_sunny_outlined,
    'cloud' => Icons.cloud_outlined,
    'flame' || 'fire' => Icons.local_fire_department_outlined,
    'heart' => Icons.favorite_border_rounded,
    'home' || 'house' => Icons.home_outlined,
    'plane' || 'flight' || 'travel' => Icons.flight_outlined,
    'train' => Icons.train_outlined,
    'car' => Icons.directions_car_outlined,
    'utensils' || 'food' => Icons.restaurant_outlined,
    'hotel' || 'bed' => Icons.hotel_outlined,
    'settings' || 'sliders' => Icons.tune_rounded,
    'search' => Icons.search_rounded,
    'filter' => Icons.filter_list_rounded,
    'refresh' || 'reset' => Icons.refresh_rounded,
    'plus' => Icons.add_rounded,
    'minus' => Icons.remove_rounded,
    'chevron-down' => Icons.keyboard_arrow_down_rounded,
    'chevron-right' => Icons.chevron_right_rounded,
    'shield' || 'lock' => Icons.shield_outlined,
    'zap' || 'bolt' => Icons.bolt_rounded,
    'tag' => Icons.sell_outlined,
    'image' || 'photo' => Icons.image_outlined,
    'user' || 'users' => Icons.group_outlined,
    _ => Icons.circle_outlined,
  };
}

/// Formats finite numbers cleanly without binary float tails.
String formatUiNumber(num? value) {
  if (value == null || !value.isFinite) return '—';
  final d = value.toDouble();
  if (d == 0) return '0';
  if (d.abs() >= 1e12 || d.abs() < 0.0001) return d.toStringAsExponential(3);
  if (d == d.roundToDouble()) return d.round().toString();
  return d.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Formats any scalar value with optional unit.
String formatUiValue(Object? value, {String unit = ''}) {
  if (value == null) return '—';
  final core = value is num ? formatUiNumber(value) : value.toString();
  if (unit.trim().isEmpty) return core;
  if (core.endsWith(unit.trim())) return core;
  final compactUnit = unit == '%' || unit == '％' || unit == '°C' || unit == '°F';
  return compactUnit ? '$core$unit' : '$core $unit';
}
