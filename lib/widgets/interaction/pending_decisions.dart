import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/chat_backend_interaction_bottom_bar.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
          ),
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
                Icon(AppChatIcon.pending.icon, size: AppChatIcon.pending.size),
                const SizedBox(width: 4),
                Text(count.toString(),
                    style: context.uiType(14,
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
  const PendingDecisionPanel({super.key});

  @override
  ConsumerState<PendingDecisionPanel> createState() =>
      _PendingDecisionPanelState();
}

class _PendingDecisionPanelState extends ConsumerState<PendingDecisionPanel> {
  final _focusNode = FocusNode();
  final _panel = GlobalKey();
  Object? _selection;
  final _submissions = <Object, DecisionSubmission>{};

  DecisionSubmission _submissionFor(Object request) {
    _submissions
        .removeWhere((key, value) => key != request && value.action == null);
    return _submissions[request] ??
        DecisionSubmission((submission) {
          if (!mounted) return;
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
    _focusNode.dispose();
    super.dispose();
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
  double _verticalTravel = 0;

  void _collapse() {
    FocusManager.instance.primaryFocus?.unfocus();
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
    final visible = ref.watch(pendingDecisionExpandedProvider);
    if (!visible) return const SizedBox.expand();
    final batches = ref.watch(pendingDecisionBatchesProvider);
    if (batches.isEmpty) return const SizedBox.expand();
    final total = ref.watch(pendingDecisionCountProvider);
    final batch = batches.firstWhere((b) => b.key == _selection,
        orElse: () => batches.first);
    final withinBatch = ref
        .watch(questionCardDraftsProvider.select(
          (drafts) => drafts[batch.key]?.currentQuestionIndex ?? 0,
        ))
        .clamp(0, batch.count - 1);
    final page = batches
        .takeWhile((b) => b != batch)
        .fold<int>(withinBatch, (sum, b) => sum + b.count);
    final previous = page > 0 ? () => _browse(batches, page - 1) : null;
    final next = page < total - 1 ? () => _browse(batches, page + 1) : null;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final motion = spec.core.motion;
    final duration = context.motionDuration(motion.quick);
    final corners = BorderRadius.circular(spec.core.radius.lg + gap.md);
    final groupId =
        ref.watch(currentGroupProvider.select((group) => group?.id));

    // Reconnecting may reuse the same display key. The controller accepts
    // only the live reference, so never carry a busy state to a replacement.
    final request = (
      groupId,
      batch.key,
      batch.backend?.reference,
      batch.confirmation?.invocation.stepId
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (_) => _verticalTravel = 0,
          onVerticalDragUpdate: (details) =>
              _verticalTravel += details.delta.dy,
          onVerticalDragEnd: (details) {
            if (_verticalTravel > 36 || (details.primaryVelocity ?? 0) > 300) {
              _collapse();
            }
          },
          child: _DecisionNavigation(
            page: page,
            total: total,
            previous: previous,
            next: next,
            collapse: _collapse,
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            primary: false,
            key: ValueKey((request, withinBatch)),
            padding: EdgeInsets.only(
              left: gap.lg,
              right: gap.lg,
              top: gap.xs,
              bottom: total > 1 ? 0 : gap.xs,
            ),
            child: TweenAnimationBuilder<double>(
              duration: duration,
              curve: motion.easeOut,
              tween: Tween(begin: 0, end: 1),
              builder: (context, value, child) => Transform.translate(
                offset: Offset(0, gap.xs * (1 - value)),
                // A second tap on the previous item must never confirm a
                // permission that is still fading into view.
                child: IgnorePointer(
                  ignoring: value < 1,
                  child: ExcludeFocus(
                    excluding: value < 1,
                    child: Opacity(opacity: value, child: child),
                  ),
                ),
              ),
              child: _body(batch, _submissionFor(request)),
            ),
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
          autofocus: true,
          focusNode: _focusNode,
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              _collapse();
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

    _measure();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _collapse();
      },
      child: SafeArea(
        minimum: EdgeInsets.all(gap.sm),
        child: LayoutBuilder(builder: (context, constraints) {
          final maxHeight = constraints.maxHeight;
          return Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 550,
                maxHeight: maxHeight > 450 ? maxHeight * .78 : maxHeight,
              ),
              child: NotificationListener<SizeChangedLayoutNotification>(
                onNotification: (notification) {
                  _measure();
                  return false;
                },
                child: SizeChangedLayoutNotifier(
                  key: _panel,
                  child: TweenAnimationBuilder<double>(
                    duration: duration,
                    curve: motion.easeOut,
                    tween: Tween(begin: 0, end: 1),
                    builder: (context, value, child) => Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, gap.xl * (1 - value)),
                        child: child,
                      ),
                    ),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => _horizontalTravel = 0,
                      onHorizontalDragUpdate: (event) =>
                          _horizontalTravel += event.delta.dx,
                      onHorizontalDragEnd: (event) {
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
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _body(PendingDecisionBatch batch, DecisionSubmission submission) {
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
                icon: const Icon(CupertinoIcons.chevron_left, size: 15),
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
                icon: const Icon(CupertinoIcons.chevron_right, size: 15),
              ),
            ],
          ])),
          IconButton(
            tooltip: '收起待处理事项',
            onPressed: collapse,
            icon: CircleAvatar(
              radius: 15,
              backgroundColor: spec.structuredSurface,
              foregroundColor: spec.primaryText,
              child: const Icon(CupertinoIcons.chevron_down, size: 15),
            ),
          ),
        ]),
      ),
    ]);
  }
}
