import 'dart:async';
import 'dart:collection';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/chat_collection_providers.dart';
import '../providers/task_notification_navigation_provider.dart';
import '../providers/task_notifications.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'task_notification_center.dart';
import 'task_notification_entry.dart';
import 'shared/app_press_feedback.dart';

/// Shows fresh conversation notifications over the top of the visible chat.
class TaskNotificationBanner extends ConsumerStatefulWidget {
  const TaskNotificationBanner({super.key, required this.controlsOpacity});

  /// The main chat's controls fade out while its mobile drawer covers them.
  final ValueListenable<double> controlsOpacity;

  @override
  ConsumerState<TaskNotificationBanner> createState() =>
      _TaskNotificationBannerState();
}

class _TaskNotificationBannerState
    extends ConsumerState<TaskNotificationBanner> {
  static const _displayTime = Duration(seconds: 4);
  static const _maxWaiting = 3;

  final _waiting = Queue<InAppTaskNotice>();
  final _touches = <int>{};
  late final AppLifecycleListener _lifecycle;
  ModalRoute<dynamic>? _route;
  InAppTaskNotice? _loading;
  TaskNoticeSummary? _shown;
  Timer? _timer;
  bool _cancelledTouch = false;
  bool _opening = false;

  bool get _exposed {
    final state = WidgetsBinding.instance.lifecycleState;
    return (_route?.isCurrent ?? true) &&
        (state == null || state == AppLifecycleState.resumed) &&
        widget.controlsOpacity.value >= .999;
  }

  @override
  void initState() {
    super.initState();
    widget.controlsOpacity.addListener(_hideIfCovered);
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _hideIfCovered());
    ref.listenManual(currentGroupProvider.select((group) => group?.id), (
      _,
      groupId,
    ) {
      if (groupId != null) _hideForGroup(groupId);
    });
    ref.listenManual(liveInAppTaskNoticeProvider, (_, notice) {
      if (notice == null || !_exposed || _opening || _isCurrent(notice)) return;
      if (_waiting.length == _maxWaiting) _waiting.removeFirst();
      _waiting.addLast(notice);
      unawaited(_showNext());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _hideIfCovered();
  }

  @override
  void didUpdateWidget(covariant TaskNotificationBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controlsOpacity == oldWidget.controlsOpacity) return;
    oldWidget.controlsOpacity.removeListener(_hideIfCovered);
    widget.controlsOpacity.addListener(_hideIfCovered);
    _hideIfCovered();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.controlsOpacity.removeListener(_hideIfCovered);
    _timer?.cancel();
    super.dispose();
  }

  void _hideIfCovered() {
    if (_exposed) return;
    _waiting.clear();
    _touches.clear();
    _loading = null;
    _timer?.cancel();
    if (_shown != null) setState(() => _shown = null);
  }

  bool _isCurrent(InAppTaskNotice notice) =>
      ref.read(currentGroupProvider)?.id == notice.groupId;

  // Reading the start of a long answer can leave its end unread. Hide only
  // the banner, keeping the inbox and the jump-to-latest indicator intact.
  void _hideForGroup(int groupId) {
    _waiting.removeWhere((notice) => notice.groupId == groupId);
    if (_loading?.groupId == groupId) {
      _loading = null;
      unawaited(_showNext());
    }
    final shown = _shown;
    if (shown != null && shown.notice.groupId == groupId) _dismiss(shown);
  }

  bool _canShow(InAppTaskNotice notice) =>
      !_isCurrent(notice) &&
      ref
          .read(inAppTaskNoticesProvider)
          .any((entry) => entry.key == notice.key && !entry.isRead);

  Future<void> _showNext() async {
    if (_shown != null || _loading != null || _opening || !_exposed) return;
    final navigation = ref.read(taskNotificationNavigationProvider);
    while (_waiting.isNotEmpty) {
      final notice = _waiting.removeFirst();
      if (!_canShow(notice)) continue;
      _loading = notice;
      final summary = await navigation.loadSummary(notice);
      if (!mounted || !identical(_loading, notice)) return;
      _loading = null;
      if (!_exposed) return;
      if (!_canShow(notice)) continue;
      setState(() => _shown = summary);
      _scheduleDismiss(summary);
      return;
    }
  }

  void _scheduleDismiss(TaskNoticeSummary summary) {
    _timer?.cancel();
    _timer = Timer(_displayTime, () => _dismiss(summary));
  }

  void _finishTouch(TaskNoticeSummary summary, int pointer,
      {bool cancelled = false}) {
    if (!_touches.remove(pointer)) return;
    _cancelledTouch = _cancelledTouch || cancelled;
    if (_touches.isEmpty) _scheduleDismiss(summary);
  }

  void _dismiss(TaskNoticeSummary summary) {
    if (_shown?.notice.key != summary.notice.key) return;
    _timer?.cancel();
    _touches.clear();
    setState(() => _shown = null);
    unawaited(_showNext());
  }

  Future<void> _open(TaskNoticeSummary summary) async {
    if (_opening || !_exposed || _shown?.notice.key != summary.notice.key) {
      return;
    }
    _opening = true;
    _dismiss(summary);
    try {
      await openTaskNotification(
          context: context, ref: ref, notice: summary.notice);
    } finally {
      _opening = false;
      if (mounted) unawaited(_showNext());
    }
  }

  Widget _banner(TaskNoticeSummary summary, Duration duration) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final radius = BorderRadius.circular(colors.core.radius.lg);
    final tint = Color.lerp(colors.chatBackground, colors.primaryText, .12)!
        .withValues(alpha: .94);
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: colors.core.elevation.shadowColor,
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          blendMode: BlendMode.src,
          child: Material(
            key: const ValueKey('task-notification-banner'),
            color: tint,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side:
                  BorderSide(color: colors.primaryText.withValues(alpha: .12)),
            ),
            child: AppPressFeedback(
                pressedScale: 1,
                shape: RoundedRectangleBorder(borderRadius: radius),
                child: InkWell(
                  highlightColor: Colors.transparent,
                  onTap: () => _open(summary),
                  child: SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: gap.lg, vertical: gap.sm),
                      child: TaskNotificationContent(
                        item: taskNotificationItem('banner', summary),
                      ),
                    ),
                  ),
                )),
          ),
        ),
      ),
    );

    // Each axis gets Flutter's directional drag, threshold and fling handling.
    Widget dismissible(DismissDirection direction, Widget child) => Dismissible(
          key: ValueKey(direction),
          direction: direction,
          dragStartBehavior: DragStartBehavior.down,
          dismissThresholds: const {
            DismissDirection.startToEnd: .3,
            DismissDirection.endToStart: .3,
          },
          movementDuration: duration,
          resizeDuration: null,
          confirmDismiss: (_) async => !_cancelledTouch,
          onDismissed: (_) => _dismiss(summary),
          child: child,
        );

    return Semantics(
      key: ObjectKey(summary.notice),
      container: true,
      liveRegion: true,
      onDismiss: () => _dismiss(summary),
      child: Listener(
        onPointerDown: (event) {
          if (_touches.isEmpty) _cancelledTouch = false;
          _touches.add(event.pointer);
          _timer?.cancel();
        },
        onPointerUp: (event) => _finishTouch(summary, event.pointer),
        onPointerCancel: (event) =>
            _finishTouch(summary, event.pointer, cancelled: true),
        child: dismissible(
          DismissDirection.up,
          dismissible(DismissDirection.horizontal, surface),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final duration =
        context.motionDuration(context.appThemeSpec.core.motion.quick);
    final summary = _shown;
    final visible = _exposed && summary != null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: AnimatedSwitcher(
          duration: duration,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          layoutBuilder: (current, outgoing) => Stack(
            alignment: Alignment.topCenter,
            children: [
              for (final child in outgoing)
                IgnorePointer(child: ExcludeSemantics(child: child)),
              if (current != null) current,
            ],
          ),
          transitionBuilder: (child, animation) => SlideTransition(
            position: Tween(begin: const Offset(0, -1), end: Offset.zero)
                .animate(animation),
            child: FadeTransition(opacity: animation, child: child),
          ),
          child: visible ? _banner(summary, duration) : null,
        ),
      ),
    );
  }
}
