import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/task_notification_navigation_provider.dart';
import '../providers/task_notifications.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'task_notification_center.dart';
import 'task_notification_entry.dart';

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
  static const _displayTime = Duration(seconds: 5);
  static const _maxWaiting = 3;

  final _waiting = Queue<InAppTaskNotice>();
  late final AppLifecycleListener _lifecycle;
  ModalRoute<dynamic>? _route;
  Object? _load;
  TaskNoticeSummary? _shown;
  Timer? _timer;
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
    ref.listenManual(liveInAppTaskNoticeProvider, (_, notice) {
      if (notice == null || !_exposed || _opening) return;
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
    _load = null;
    _timer?.cancel();
    if (_shown != null) setState(() => _shown = null);
  }

  bool _stillUnread(InAppTaskNotice notice) => ref
      .read(inAppTaskNoticesProvider)
      .any((entry) => entry.key == notice.key && !entry.isRead);

  Future<void> _showNext() async {
    if (_shown != null || _load != null || _opening || !_exposed) return;
    final navigation = ref.read(taskNotificationNavigationProvider);
    while (_waiting.isNotEmpty) {
      final notice = _waiting.removeFirst();
      if (!_stillUnread(notice)) continue;
      final load = _load = Object();
      final summary = await navigation.loadSummary(notice);
      if (!mounted || !identical(_load, load)) return;
      _load = null;
      if (!_exposed) return;
      if (!_stillUnread(notice)) continue;
      setState(() => _shown = summary);
      if (!MediaQuery.accessibleNavigationOf(context)) {
        _timer = Timer(_displayTime, () => _dismiss(summary));
      }
      return;
    }
  }

  void _dismiss(TaskNoticeSummary summary) {
    if (_shown?.notice.key != summary.notice.key) return;
    _timer?.cancel();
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

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final summary = _shown;
    final visible = _exposed && summary != null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: AnimatedSwitcher(
          duration: context.motionDuration(colors.core.motion.quick),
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
          child: visible
              ? Semantics(
                  key: ObjectKey(summary.notice),
                  container: true,
                  liveRegion: true,
                  child: Material(
                    key: const ValueKey('task-notification-banner'),
                    color: colors.chatBackground,
                    elevation: 5,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(colors.core.radius.lg),
                      side: BorderSide(color: colors.divider),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: () => _open(summary),
                            child: Padding(
                              padding: EdgeInsetsDirectional.fromSTEB(
                                  gap.lg, gap.sm, gap.xs, gap.sm),
                              child: TaskNotificationContent(
                                item: taskNotificationItem('banner', summary),
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsetsDirectional.only(end: gap.xs),
                          child: IconButton(
                            tooltip: '关闭通知横幅',
                            onPressed: () => _dismiss(summary),
                            icon: Icon(Icons.close_rounded,
                                color: colors.secondaryText, size: 18),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}
