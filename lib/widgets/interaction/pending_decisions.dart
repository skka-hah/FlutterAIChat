import 'dart:async';

import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/chat_backend_interaction_bottom_bar.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_drag_to_collapse.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ask_user_question_card.dart';
import 'decision_submission.dart';

export 'package:ai_chat/providers/pending_decision_providers.dart'
    show pendingDecisionExpandedProvider;

/// Compact composer entry point. Arriving requests never steal input focus.
class PendingDecisionButton extends ConsumerWidget {
  const PendingDecisionButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(pendingDecisionCountProvider);
    if (count == 0 || ref.watch(pendingDecisionExpandedProvider)) {
      return const SizedBox.shrink();
    }
    final spec = context.appThemeSpec;
    final color = spec.workflowWarning;
    final hint = '${AppChatIcon.pending.label} $count 项';
    return AppPressFeedback(
      shape: const StadiumBorder(),
      tintColor: color,
      child: Tooltip(
        message: hint,
        child: TextButton(
          key: const ValueKey('pending-decision-button'),
          style: TextButton.styleFrom(
            foregroundColor: color,
            minimumSize: const Size.square(44),
            padding: EdgeInsets.zero,
            shape: const StadiumBorder(),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(color)),
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            ref.read(pendingDecisionExpandedProvider.notifier).state = true;
          },
          child: ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: ShapeDecoration(
                shape: const StadiumBorder(),
                color: color.withValues(alpha: .11),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AppIcon(AppChatIcon.pending.icon,
                    size: AppChatIcon.pending.size,
                    optical: AppChatIcon.pending.optical),
                const SizedBox(width: 4),
                Text(count.toString(),
                    style: context.uiText(AppTextRole.body,
                        color: color, weight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A nonmodal bottom panel anchored to the page. The conversation remains
/// scrollable behind it. Only the current decision enters the widget tree.
class PendingDecisionPanel extends ConsumerStatefulWidget {
  const PendingDecisionPanel({super.key, this.controlsOpacity});

  /// Tracks when the chat controls are visible behind the drawer.
  final ValueListenable<double>? controlsOpacity;

  @override
  ConsumerState<PendingDecisionPanel> createState() =>
      _PendingDecisionPanelState();
}

class _PendingDecisionPanelState extends ConsumerState<PendingDecisionPanel> {
  final _focusNode = FocusNode();
  final _panel = GlobalKey();
  final _viewport = GlobalKey();
  late final AppLifecycleListener _lifecycle;
  int? _groupId;
  Object? _selection;
  bool _automaticOpen = false;
  final _offered = <Object>{};
  final _submissions = <Object, DecisionSubmission>{};
  Offset? _releasedAt;
  ({Object request, Offset position})? _lastSubmission;
  Timer? _tapExpiry;

  void _recordRelease(PointerUpEvent event) {
    // The button handles this pointer immediately after the hit-test path.
    // A subsequent keyboard or accessibility action has no pointer location.
    _releasedAt = event.position;
    scheduleMicrotask(() => _releasedAt = null);
  }

  void _guardApproval(Object request, PointerDownEvent event) {
    final last = _lastSubmission;
    if (last != null &&
        last.request != request &&
        (event.position - last.position).distance <= kDoubleTapSlop) {
      WidgetsBinding.instance.cancelPointer(event.pointer);
    }
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => setState(() {}));
    widget.controlsOpacity?.addListener(_controlsChanged);
  }

  @override
  void didUpdateWidget(PendingDecisionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controlsOpacity == widget.controlsOpacity) return;
    oldWidget.controlsOpacity?.removeListener(_controlsChanged);
    widget.controlsOpacity?.addListener(_controlsChanged);
  }

  DecisionSubmission _submissionFor(Object request) {
    return _submissions[request] ??
        DecisionSubmission((submission) {
          if (!mounted) return;
          final position = _releasedAt;
          if (submission.action != null && position != null) {
            // Keep the double-tap window across an empty frame or a replaced
            // panel, independent of animation duration and reduced motion.
            _lastSubmission = (request: request, position: position);
            _tapExpiry?.cancel();
            _tapExpiry = Timer(kDoubleTapTimeout, () => _lastSubmission = null);
          }
          setState(() {
            if (submission.action == null && submission.error == null) {
              _submissions.remove(request);
            } else {
              _submissions[request] = submission;
            }
          });
        });
  }

  @override
  void dispose() {
    _tapExpiry?.cancel();
    widget.controlsOpacity?.removeListener(_controlsChanged);
    _lifecycle.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _controlsVisible => (widget.controlsOpacity?.value ?? 1) == 1;

  void _controlsChanged() {
    if (_controlsVisible) _offerPendingDecision(_groupId);
  }

  void _offerPendingDecision(int? groupId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_controlsVisible ||
          ModalRoute.of(context)?.isCurrent == false ||
          ref.read(currentGroupProvider)?.id != groupId ||
          ref.read(pendingDecisionExpandedProvider)) {
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      final drafting = ref.read(focusNodeProvider).hasFocus &&
          ref.read(textControllerProvider).text.isNotEmpty;
      final dictating =
          ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
              false;
      if (drafting || dictating) return;

      final next = ref
          .read(pendingDecisionBatchesProvider)
          .where((batch) => !_offered.contains(batch.key))
          .firstOrNull;
      if (next == null) return;
      _selection = next.key;
      _automaticOpen = true;
      ref.read(pendingDecisionExpandedProvider.notifier).state = true;
    });
  }

  void _measure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ref.read(pendingDecisionExpandedProvider)) return;
      final height = _panel.currentContext?.size?.height;
      if (height == null) return;
      final inset = MediaQuery.paddingOf(context).bottom;
      final next = height +
          inset.clamp(context.appThemeSpec.core.spacing.sm, double.infinity);
      final measured = ref.read(pendingDecisionHeightProvider.notifier);
      if ((next - measured.state).abs() > .5) measured.state = next;
    });
  }

  double _horizontalTravel = 0;
  int? _lastPage;
  int _direction = 0;

  void _collapse() {
    _focusNode.unfocus();
    _automaticOpen = false;
    ref.read(pendingDecisionExpandedProvider.notifier).state = false;
  }

  void _browse(List<PendingDecisionBatch> batches, int position) {
    if (position < 0) return;
    for (final batch in batches) {
      if (position < batch.count) {
        _focusNode.requestFocus();
        if (batch.count > 1) {
          ref.read(questionCardDraftsProvider.notifier).setCurrentQuestionIndex(
                messageId: batch.key,
                index: position,
              );
        }
        setState(() => _selection = batch.key);
        return;
      }
      position -= batch.count;
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ref.watch(
      currentGroupProvider.select((group) => group?.id),
    );
    if (_groupId != groupId) {
      _groupId = groupId;
      _selection = null;
      _lastPage = null;
      _automaticOpen = false;
      _offered.clear();
    }
    final visible = ref.watch(pendingDecisionExpandedProvider);
    final batches = ref.watch(pendingDecisionBatchesProvider);
    // Reconnecting may reuse the same display key. The controller accepts
    // only the live reference, so never carry a busy state to a replacement.
    Object identity(PendingDecisionBatch item) => (
          groupId,
          item.key,
          item.backend?.reference,
          item.confirmation?.invocation.stepId
        );
    // The panel may close or browse another question while a request fails.
    // Retain its recovery actions until the owning request actually leaves.
    _submissions.removeWhere((key, value) =>
        value.action == null && !batches.any((item) => identity(item) == key));
    _offered.retainAll(batches.map((batch) => batch.key));
    if (!visible || batches.isEmpty) {
      _automaticOpen = false;
      _lastPage = null;
    }
    if (batches.isEmpty) return const SizedBox.expand();
    if (!visible) {
      if (ModalRoute.isCurrentOf(context) == false ||
          batches.every((batch) => _offered.contains(batch.key))) {
        return const SizedBox.expand();
      }
      final voice = ref.watch(voiceInputControllerProvider);
      return ListenableBuilder(
        listenable: Listenable.merge([
          ref.watch(focusNodeProvider),
          ref.watch(textControllerProvider),
          voice,
        ]),
        builder: (_, __) {
          _offerPendingDecision(groupId);
          return const SizedBox.expand();
        },
      );
    }
    _offered.addAll(batches.map((batch) => batch.key));
    final total = ref.watch(pendingDecisionCountProvider);
    final batch = batches.firstWhere((b) => b.key == _selection,
        orElse: () => batches.first);
    _selection = batch.key;
    final withinBatch = ref
        .watch(questionCardDraftsProvider.select(
          (drafts) => drafts[batch.key]?.currentQuestionIndex ?? 0,
        ))
        .clamp(0, batch.count - 1);
    final page = batches
        .takeWhile((b) => b != batch)
        .fold<int>(withinBatch, (sum, b) => sum + b.count);
    final opening = _lastPage == null;
    if (page != _lastPage) {
      _direction = _lastPage == null ? 0 : page.compareTo(_lastPage!);
      _lastPage = page;
    }
    final previous = page > 0 ? () => _browse(batches, page - 1) : null;
    final next = page < total - 1 ? () => _browse(batches, page + 1) : null;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final duration = context.motionDuration(motion.quick);
    final corners = BorderRadius.circular(spec.core.radius.lg + gap.md);
    final primaryFocus = FocusManager.instance.primaryFocus;
    final request = identity(batch);
    final body = Listener(
      onPointerUp: _recordRelease,
      child: _body(batch, _submissionFor(request),
          (event) => _guardApproval(request, event)),
    );
    Widget buildPanel(BuildContext context, Widget Function(Widget) handle,
        VoidCallback collapse, bool moving) {
      final editing = moving &&
          _focusNode.hasFocus &&
          FocusManager.instance.primaryFocus?.context
                  ?.findAncestorWidgetOfExactType<EditableText>() !=
              null;
      // Bypass AnimatedSize in reduced motion. Reparent the same viewport
      // when the setting changes so the cursor and scroll position survive.
      final viewport = KeyedSubtree(
        key: _viewport,
        child: SingleChildScrollView(
          primary: false,
          key: ValueKey((request, withinBatch)),
          padding: EdgeInsets.only(
            left: gap.lg,
            right: gap.lg,
            top: gap.xs,
            bottom: total > 1 ? 0 : gap.xs,
          ),
          child: _DecisionTransition(
            opening: opening,
            direction: _direction,
            moving: moving,
            editing: editing,
            child: body,
          ),
        ),
      );
      final content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          handle(_DecisionNavigation(
            page: page,
            total: total,
            previous: previous,
            next: next,
            collapse: collapse,
          )),
          Flexible(
            child: duration == Duration.zero
                ? viewport
                : AnimatedSize(
                    duration: duration,
                    curve: motion.easeOut,
                    alignment: Alignment.topCenter,
                    child: viewport,
                  ),
          ),
          if (total > 1) ...[
            SizedBox(height: gap.xs),
            SizedBox(
              width: 76,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: spec.structuredSurface,
                ),
                child: AnimatedAlign(
                  key: ValueKey(duration == Duration.zero),
                  alignment: Alignment(page * 2 / (total - 1) - 1, 0),
                  duration: duration,
                  curve: motion.easeOut,
                  child: Container(
                    width: (76 / total).clamp(6, 38),
                    height: 3,
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: spec.workflowWarning,
                    ),
                  ),
                ),
              ),
            ),
          ],
          SizedBox(height: gap.lg),
        ],
      );

      final surface = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: corners,
          boxShadow: [
            BoxShadow(
              color: spec.primaryText.withValues(alpha: .12),
              blurRadius: gap.xl,
              offset: Offset(0, gap.xxs),
            ),
          ],
        ),
        child: Material(
          key: const ValueKey('pending-decision-panel'),
          color: spec.paper,
          shape: RoundedRectangleBorder(
            borderRadius: corners,
            side: BorderSide(color: spec.divider),
          ),
          clipBehavior: Clip.antiAlias,
          child: Focus(
            autofocus: !_automaticOpen ||
                primaryFocus == null ||
                primaryFocus is FocusScopeNode,
            focusNode: _focusNode,
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              if (moving) return KeyEventResult.handled;
              if (event.logicalKey == LogicalKeyboardKey.escape) {
                collapse();
                return KeyEventResult.handled;
              }
              // Editing a free response owns keyboard caret movement.
              if (!node.hasPrimaryFocus &&
                  FocusManager.instance.primaryFocus?.context
                          ?.findAncestorWidgetOfExactType<EditableText>() !=
                      null) {
                return KeyEventResult.ignored;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                previous?.call();
              } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                next?.call();
              } else {
                return KeyEventResult.ignored;
              }
              return KeyEventResult.handled;
            },
            child: content,
          ),
        ),
      );

      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) collapse();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => _horizontalTravel = 0,
          onHorizontalDragUpdate: (event) =>
              _horizontalTravel += event.delta.dx,
          onHorizontalDragEnd: (event) {
            if (moving) return;
            final dx = _horizontalTravel;
            final velocity = event.primaryVelocity ?? 0;
            if (dx.abs() < 40 && velocity.abs() < 320) return;
            if ((dx.abs() >= 40 ? dx : velocity) < 0) {
              next?.call();
            } else {
              previous?.call();
            }
          },
          child: surface,
        ),
      );
    }

    _measure();
    return SafeArea(
      minimum: EdgeInsets.all(gap.sm),
      child: LayoutBuilder(builder: (context, constraints) {
        final maxHeight = constraints.maxHeight;
        return Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 550,
              // Follow the keyboard continuously. A single inset pixel at
              // the compact threshold must never expose 99 extra pixels.
              maxHeight: maxHeight <= 450
                  ? maxHeight
                  : (maxHeight * .78).clamp(450, maxHeight),
            ),
            child: NotificationListener<SizeChangedLayoutNotification>(
              onNotification: (notification) {
                _measure();
                return false;
              },
              child: SizeChangedLayoutNotifier(
                key: _panel,
                child: AppDragToCollapse(
                  key: ValueKey(request),
                  entranceOffset: opening ? gap.xl : 0,
                  builder: buildPanel,
                  onCollapsed: () {
                    if (ref.read(currentGroupProvider)?.id == groupId &&
                        ref.read(pendingDecisionExpandedProvider) &&
                        ref
                            .read(pendingDecisionBatchesProvider)
                            .any((item) => identity(item) == request)) {
                      _collapse();
                    }
                  },
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _body(PendingDecisionBatch batch, DecisionSubmission submission,
      ValueChanged<PointerDownEvent> onApprovalPointerDown) {
    final question = batch.question;
    if (question != null) {
      return AskUserQuestionCard(message: question, submission: submission);
    }
    final backend = batch.backend;
    if (backend != null) {
      if (backend.questions.isNotEmpty) {
        return AskUserQuestionCard.backend(
            interaction: backend, submission: submission);
      }
      return ChatBackendInteractionBottomBar(
        submission: submission,
        onApprovalPointerDown: onApprovalPointerDown,
        interaction: backend,
        onAction: (action, payload) =>
            ref.read(chatControllerProvider).resolveBackendPendingInteraction(
                  backend,
                  action: action,
                  payload: payload,
                ),
      );
    }
    final confirmation = batch.confirmation!;
    final controller = ref.read(chatControllerProvider);
    return ToolConfirmationBottomBar(
      submission: submission,
      onApprovalPointerDown: onApprovalPointerDown,
      message: confirmation.message,
      invocation: confirmation.invocation,
      onContinue: () => controller.confirmToolInvocation(confirmation.message),
      onCancel: () => controller.cancelToolInvocation(confirmation.message),
      onContinueAndTrust: () => controller.confirmToolInvocation(
        confirmation.message,
        trustTool: true,
      ),
    );
  }
}

// A new scroll view owns each decision. Its first mount either accompanies
// panel entry or replaces a previous item that could still be tapped.
class _DecisionTransition extends StatefulWidget {
  const _DecisionTransition({
    required this.opening,
    required this.direction,
    required this.moving,
    required this.editing,
    required this.child,
  });

  final bool opening;
  final int direction;
  final bool moving;
  final bool editing;
  final Widget child;

  @override
  State<_DecisionTransition> createState() => _DecisionTransitionState();
}

class _DecisionTransitionState extends State<_DecisionTransition>
    with SingleTickerProviderStateMixin {
  late final _progress =
      AnimationController(vsync: this, value: widget.opening ? 1 : 0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _progress.value = 1;
    } else if (_progress.isDismissed) {
      _progress.duration = context.appThemeSpec.core.motion.quick;
      _progress.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final core = context.appThemeSpec.core;
    return AnimatedBuilder(
      animation: _progress,
      builder: (context, child) {
        final value = core.motion.easeOut.transform(_progress.value);
        final blocked = widget.moving || !_progress.isCompleted;
        return Transform.translate(
          offset: Offset(widget.direction * core.spacing.md * (1 - value), 0),
          child: AbsorbPointer(
            absorbing: blocked,
            child: ExcludeFocus(
              // A short drag must not dismiss the active keyboard.
              excluding: blocked && !widget.editing,
              child: ExcludeSemantics(
                excluding: blocked,
                child: Opacity(opacity: value, child: child),
              ),
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _DecisionNavigation extends StatelessWidget {
  const _DecisionNavigation({
    required this.page,
    required this.total,
    required this.previous,
    required this.next,
    required this.collapse,
  });

  final int page;
  final int total;
  final VoidCallback? previous;
  final VoidCallback? next;
  final VoidCallback collapse;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Column(children: [
      SizedBox(height: gap.sm),
      Container(
        width: 32,
        height: 4,
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: spec.secondaryText.withValues(alpha: .24),
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: gap.sm),
        child: Row(children: [
          Expanded(
              child: Row(children: [
            if (total > 1) ...[
              IconButton(
                tooltip: '查看上一项',
                onPressed: previous,
                icon: const Icon(LucideIcons.chevronLeft, size: 15),
              ),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  label: '第 ${page + 1} 项，共 $total 项',
                  excludeSemantics: true,
                  child: Text('${page + 1} / $total',
                      style: context.uiType(15, weight: FontWeight.w600)),
                ),
              ),
              IconButton(
                tooltip: '查看下一项',
                onPressed: next,
                icon: const Icon(LucideIcons.chevronRight, size: 15),
              ),
            ],
          ])),
          AppPressFeedback(
            shape: const CircleBorder(),
            tintSize: const Size.square(30),
            child: IconButton(
              tooltip: '收起待处理事项',
              onPressed: collapse,
              style: ButtonStyle(
                  overlayColor:
                      AppPressFeedback.inklessOverlay(spec.primaryText)),
              icon: CircleAvatar(
                radius: 15,
                backgroundColor: spec.structuredSurface,
                foregroundColor: spec.primaryText,
                child: const Icon(LucideIcons.chevronDown, size: 15),
              ),
            ),
          ),
        ]),
      ),
    ]);
  }
}
