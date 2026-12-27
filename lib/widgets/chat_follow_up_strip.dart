import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat/send_message_request.dart';
import '../models/chat_group.dart';
import '../providers/chat_providers.dart';
import '../services/follow_up_dispatch_queue.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_spec.dart';
import 'animations/action_mark.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_press_feedback.dart';

/// A stopped local turn still owns its queue until cleanup finishes. Check at
/// the action boundary because cancellation doesn't change the send phase.
bool deferIfTurnStopping(BuildContext context, WidgetRef ref,
    {bool hasDraft = false}) {
  final group = ref.read(currentGroupProvider);
  final id = group?.id;
  if (id == null || group?.backendId != localAgentBackendId) return false;
  final run = ref.read(agentRunManagerProvider).mainTurnForGroup(id);
  if (run?.isCancellationRequested != true) return false;
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(hasDraft ? '正在停止回答，草稿已保留，请稍后再发送。' : '正在停止回答，请稍候。'),
    ));
  return true;
}

/// The latest three submissions above the editor, expandable in place.
class ChatFollowUpStrip extends ConsumerWidget {
  const ChatFollowUpStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = ref.watch(currentGroupProvider);
    if (group == null || group.backendId != localAgentBackendId) {
      return const SizedBox.shrink();
    }
    final id = group.id;
    final queue = id == null
        ? ref.watch(draftFollowUpDispatchQueueProvider(group.createdAt))
        : ref.watch(followUpDispatchQueueProvider(id));
    return _GroupQueue(key: ObjectKey(queue), groupId: id, queue: queue);
  }
}

final _canSteer = Provider.autoDispose<bool>((ref) {
  final phase = ref.watch(sendPhaseProvider);
  return phase != ChatSendPhase.idle &&
      phase != ChatSendPhase.awaitingConfirmation &&
      ref.watch(chatBackendCapabilitiesProvider).canSteer &&
      ref.watch(activePendingToolConfirmationProvider) == null &&
      ref.watch(activeChatBackendPendingInteractionProvider) == null;
});

const _previewCount = 3;
const _target = 44.0;

class _GroupQueue extends ConsumerStatefulWidget {
  const _GroupQueue({
    super.key,
    required this.groupId,
    required this.queue,
  });

  final int? groupId;
  final FollowUpDispatchQueue queue;

  @override
  ConsumerState<_GroupQueue> createState() => _GroupQueueState();
}

class _GroupQueueState extends ConsumerState<_GroupQueue> {
  final _timers = <PendingFollowUpRequest, Timer>{};
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    widget.queue.addListener(_onChange);
    _syncReceipts();
  }

  @override
  void dispose() {
    widget.queue.removeListener(_onChange);
    for (final timer in _timers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  void _onChange() => setState(_syncReceipts);

  // Claimed receipts can disappear behind the fold before their timeout.
  // Own the timers here so hidden receipts also leave the queue.
  void _syncReceipts() {
    final queue = widget.queue;
    final entries = queue.entriesForGroup(widget.groupId);
    if (entries.length <= _previewCount) _expanded = false;
    for (final entry in entries) {
      if (entry.stage == FollowUpStage.included ||
          entry.stage == FollowUpStage.sent) {
        _timers.putIfAbsent(entry, () {
          return Timer(const Duration(seconds: 4), () {
            _timers.remove(entry);
            queue.dismiss(entry);
          });
        });
      }
    }
  }

  bool _owns(PendingFollowUpRequest entry) {
    if (!mounted) return false;
    final group = ref.read(currentGroupProvider);
    if (group == null ||
        group.backendId != localAgentBackendId ||
        group.id != entry.groupId) {
      return false;
    }
    final queue = group.id == null
        ? ref.read(draftFollowUpDispatchQueueProvider(group.createdAt))
        : ref.read(followUpDispatchQueueProvider(group.id!));
    return identical(widget.queue, queue) &&
        queue.entriesForGroup(group.id).contains(entry);
  }

  void _restore(PendingFollowUpRequest entry, {required bool withdraw}) {
    if (!_owns(entry)) return;
    if (withdraw) {
      // The planner may have claimed this row during a pointer gesture.
      if (!entry.canWithdraw) return;
      widget.queue.withdraw(entry);
    }
    final draft = ref.read(activeComposerDraftProvider);
    if (draft.text.text.isNotEmpty ||
        draft.document.nodes.isNotEmpty ||
        ref.read(composerAttachmentsProvider).isNotEmpty ||
        (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
            false)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(withdraw ? '已撤回，可稍后放回输入框' : '请先处理输入框中的内容'),
        ));
      return;
    }
    final text = entry.request.text;
    draft.text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    draft.document.setPlainText(text);
    ref.read(composerAttachmentsProvider.notifier).state =
        entry.request.attachments;
    widget.queue.dismiss(entry);
    ref.read(focusNodeProvider).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final entries = widget.queue.entriesForGroup(widget.groupId);
    final duration = context.motionDuration(spec.core.motion.quick);
    final canSteer = entries.isNotEmpty && ref.watch(_canSteer);
    final content = entries.isEmpty
        ? const SizedBox.shrink()
        : LayoutBuilder(
            builder: (context, constraints) => _buildPanel(
                context, spec, entries, canSteer, constraints.maxHeight),
          );
    if (duration == Duration.zero) return content;
    return AnimatedSize(
      alignment: Alignment.bottomCenter,
      duration: duration,
      curve: spec.core.motion.easeOut,
      child: content,
    );
  }

  Widget _buildPanel(
    BuildContext context,
    AppThemeSpec spec,
    List<PendingFollowUpRequest> entries,
    bool canSteer,
    double maxHeight,
  ) {
    final media = MediaQuery.of(context);
    final view = View.of(context);
    // A resizing Scaffold consumes the keyboard inset before its body builds.
    final keyboard = math.max(media.viewInsets.bottom,
        view.viewInsets.bottom / view.devicePixelRatio);
    final available = media.size.height - keyboard - media.padding.vertical;
    final gap = spec.core.spacing;
    final extent = math.max(_target, media.textScaler.scale(14) * 1.4 + gap.xs);
    // Keep all three previews whenever the editor leaves room for them.
    final budget = math.min(
        maxHeight - gap.xxs, math.max(_previewCount * extent, available * .45));
    final rows = (budget / extent).floor().clamp(1, 6);
    final overflow =
        math.max<int>(0, entries.length - math.min<int>(rows, _previewCount));
    final count = _expanded ? entries.length : entries.length - overflow;
    final height = math.min(rows, count) * extent;
    final list = ListView.builder(
      // Open at the earlier messages, collapse back to the newest.
      key: ValueKey(_expanded),
      primary: false,
      padding: EdgeInsets.zero,
      itemExtent: extent,
      itemCount: count,
      itemBuilder: (context, index) {
        final entry = entries[entries.length - count + index];
        final wasPending = entry.canWithdraw;
        return _Receipt(
          key: ObjectKey(entry),
          entry: entry,
          onPromote: canSteer && entry.canPromote
              ? () {
                  if (_owns(entry) &&
                      ref.read(_canSteer) &&
                      !deferIfTurnStopping(context, ref)) {
                    widget.queue.promote(entry);
                  }
                }
              : null,
          onRestore: () => _restore(entry, withdraw: wasPending),
          onDismiss: () {
            if (_owns(entry)) widget.queue.dismiss(entry);
          },
        );
      },
    );
    return Padding(
      padding: EdgeInsets.only(bottom: gap.xxs),
      child: Material(
        key: const ValueKey('chat-follow-up-panel'),
        borderRadius: BorderRadius.circular(spec.core.radius.lg),
        color: spec.structuredSurface,
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: height,
          child: Row(
            children: [
              if (overflow > 0)
                _FoldButton(
                  overflow: overflow,
                  total: entries.length,
                  expanded: _expanded,
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
              Expanded(child: list),
            ],
          ),
        ),
      ),
    );
  }
}

class _FoldButton extends StatelessWidget {
  const _FoldButton({
    required this.overflow,
    required this.total,
    required this.expanded,
    required this.onPressed,
  });

  final int overflow;
  final int total;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final motion = spec.core.motion;
    final gap = spec.core.spacing;
    final control = Container(
      padding: EdgeInsets.all(gap.xs),
      decoration: BoxDecoration(
        color: spec.paper,
        borderRadius: BorderRadius.circular(spec.core.radius.pill),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedRotation(
            turns: expanded ? .5 : 0,
            duration: context.motionDuration(motion.quick),
            curve: motion.easeOut,
            child: Icon(AppChatIcon.expand.icon,
                size: AppChatIcon.expand.size, color: spec.secondaryText),
          ),
          Text(expanded ? '$total' : '+$overflow',
              style: context.uiType(13,
                  color: spec.secondaryText, weight: FontWeight.w600)),
        ],
      ),
    );
    return Semantics(
      expanded: expanded,
      child: Tooltip(
        message: expanded ? '收起较早消息' : '展开更早的 $overflow 条消息',
        child: AppPressFeedback(
          child: InkWell(
            onTap: onPressed,
            child: Container(
              width: _target,
              height: double.infinity,
              padding: EdgeInsetsDirectional.only(start: gap.xs),
              alignment: Alignment.center,
              child: FittedBox(fit: BoxFit.scaleDown, child: control),
            ),
          ),
        ),
      ),
    );
  }
}

class _Receipt extends StatelessWidget {
  const _Receipt({
    super.key,
    required this.entry,
    required this.onPromote,
    required this.onRestore,
    required this.onDismiss,
  });

  final PendingFollowUpRequest entry;
  final VoidCallback? onPromote;
  final VoidCallback onRestore;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final gap = spec.core.spacing;
    final request = entry.request;
    final steer = request.dispatchMode == SendMessageDispatchMode.steer;
    final recoverable = entry.stage == FollowUpStage.recovered ||
        entry.stage == FollowUpStage.failed ||
        entry.stage == FollowUpStage.cancelled;
    final (icon, label, tint) = switch (entry.stage) {
      FollowUpStage.waiting => (
          AppChatIcon.promote.icon,
          '补充待处理',
          spec.workflowRunning
        ),
      FollowUpStage.queued => (
          AppChatIcon.queued.icon,
          steer ? '已转入下一轮' : AppChatIcon.queued.label,
          spec.semantic.text.tertiary
        ),
      FollowUpStage.adding => (null, '正在加入本轮', spec.workflowRunning),
      FollowUpStage.sending => (null, '下一轮待发送', spec.workflowRunning),
      FollowUpStage.included => (
          CupertinoIcons.checkmark,
          '已加入本轮',
          spec.workflowSuccess
        ),
      FollowUpStage.sent => (
          CupertinoIcons.checkmark,
          steer ? '已转到下一轮并发送' : '下一轮已发送',
          spec.workflowSuccess
        ),
      FollowUpStage.cancelled => (
          CupertinoIcons.nosign,
          '追加已取消',
          spec.secondaryText
        ),
      FollowUpStage.failed => (
          CupertinoIcons.exclamationmark_circle,
          '追加发送失败',
          spec.semantic.state.error
        ),
      FollowUpStage.recovered => (
          CupertinoIcons.arrow_counterclockwise,
          '上次追加待核对',
          spec.workflowWarning
        ),
    };
    final preview = request.text.trim().isEmpty
        ? '${request.attachments.length} 个附件'
        : request.text.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
    return Semantics(
      container: true,
      liveRegion: true,
      child: Row(
        children: [
          SizedBox(width: gap.md),
          Tooltip(
            message: label,
            child: icon == null
                ? ActionMark(
                    glyph: entry.stage == FollowUpStage.adding
                        ? ActionGlyph.write
                        : ActionGlyph.share,
                    running: true,
                    size: AppChatIcon.queued.size,
                  )
                : Icon(icon, color: tint, size: AppChatIcon.queued.size),
          ),
          SizedBox(width: gap.xs),
          Expanded(
            child: Tooltip(
              message: preview,
              excludeFromSemantics: true,
              child: Text(
                preview,
                style: context.uiType(14,
                    color: recoverable ? spec.secondaryText : spec.primaryText),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (onPromote != null)
            _action(
                context,
                AppChatIcon.promote.label,
                Icon(AppChatIcon.promote.icon, size: AppChatIcon.promote.size),
                onPromote!,
                highlighted: true),
          if (entry.canWithdraw || recoverable)
            _action(
                context,
                recoverable ? '放回输入框' : AppChatIcon.undo.label,
                Icon(AppChatIcon.undo.icon, size: AppChatIcon.undo.size),
                onRestore),
          if (recoverable)
            _action(context, '移除追加记录',
                const Icon(CupertinoIcons.xmark, size: 16), onDismiss),
          if (!entry.canWithdraw && !recoverable) SizedBox(width: gap.md),
        ],
      ),
    );
  }

  Widget _action(
    BuildContext context,
    String label,
    Icon icon,
    VoidCallback onPressed, {
    bool highlighted = false,
  }) {
    final spec = AppThemeSpec.of(context);
    return AppPressFeedback(
      child: IconButton(
        tooltip: label,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          fixedSize: const Size.square(_target),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor:
              highlighted ? spec.workflowRunning : spec.secondaryText,
        ),
        icon: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: highlighted
                ? spec.workflowRunning.withValues(alpha: .09)
                : spec.paper,
          ),
          child: Padding(
            padding: EdgeInsets.all(spec.core.spacing.md / 2),
            child: icon,
          ),
        ),
      ),
    );
  }
}
