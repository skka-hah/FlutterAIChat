import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/chat/send_message_request.dart';
import '../providers/assistant_task_providers.dart';
import '../providers/chat_providers.dart';
import '../services/follow_up_dispatch_queue.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_spec.dart';
import '../utils/logger.dart';
import 'animations/action_mark.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';

/// A stopped local turn still owns its queue until cleanup finishes. Check at
/// the action boundary because cancellation doesn't change the send phase.
bool deferIfTurnStopping(BuildContext context, WidgetRef ref,
    {bool hasDraft = false}) {
  final group = ref.read(currentGroupProvider);
  final id = group?.id;
  if (id == null || group?.isLocal != true) return false;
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
    if (group == null || !group.isLocal) {
      return const SizedBox.shrink();
    }
    final id = group.id;
    final queue = id == null
        ? ref.watch(draftFollowUpDispatchQueueProvider(group.createdAt))
        : ref.watch(followUpDispatchQueueProvider(id));
    final signals = (
      history: ref.watch(scrollControllerProvider),
      focus: ref.watch(focusNodeProvider),
      editor: ref.watch(textControllerProvider),
    );
    // A restored draft or a new provider scope can replace these independently.
    return _GroupQueue(
      key: ValueKey((queue, signals)),
      groupId: id,
      queue: queue,
      signals: signals,
    );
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
    required this.signals,
  });

  final int? groupId;
  final FollowUpDispatchQueue queue;
  final ({
    ScrollController history,
    FocusNode focus,
    TextEditingController editor,
  }) signals;

  @override
  ConsumerState<_GroupQueue> createState() => _GroupQueueState();
}

enum _ReadingMode { preview, compact, revealed }

class _GroupQueueState extends ConsumerState<_GroupQueue> {
  final _timers = <PendingFollowUpRequest, Timer>{};
  bool _expanded = false;
  _ReadingMode _reading = _ReadingMode.preview;

  @override
  void initState() {
    super.initState();
    widget.signals.history.addListener(_onScroll);
    widget.signals.focus.addListener(_onFocus);
    widget.signals.editor.addListener(_onEdit);
    widget.queue.addListener(_onChange);
    _syncReceipts();
  }

  @override
  void dispose() {
    widget.signals.history.removeListener(_onScroll);
    widget.signals.focus.removeListener(_onFocus);
    widget.signals.editor.removeListener(_onEdit);
    widget.queue.removeListener(_onChange);
    for (final timer in _timers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  void _onFocus() {
    if (widget.signals.focus.hasFocus) _onEdit();
  }

  void _onEdit() {
    if (_reading == _ReadingMode.compact) {
      // The composer can synchronize selection while rebuilding its field.
      scheduleMicrotask(() {
        if (mounted && _reading == _ReadingMode.compact) _showLatest();
      });
    }
  }

  void _showLatest() {
    if (_reading != _ReadingMode.preview) {
      setState(() => _reading = _ReadingMode.preview);
    }
  }

  void _onScroll() {
    if (widget.signals.history.positions.length != 1) return;
    final position = widget.signals.history.position;
    // Leave room for the panel itself to shrink without triggering a rebound.
    // Programmatic jumps and streaming layout corrections never minimize it.
    if (_reading != _ReadingMode.preview &&
        position.extentAfter <= 24 &&
        ref.read(readingWindowProvider) == null) {
      _showLatest();
    } else if (!_expanded &&
        _reading == _ReadingMode.preview &&
        position.userScrollDirection == ScrollDirection.forward &&
        position.extentAfter > _previewCount * _target &&
        widget.queue.entriesForGroup(widget.groupId).isNotEmpty) {
      setState(() => _reading = _ReadingMode.compact);
    }
  }

  void _onChange() => setState(_syncReceipts);

  // Claimed receipts can disappear behind the fold before their timeout.
  // Own the timers here so hidden receipts also leave the queue.
  void _syncReceipts() {
    final queue = widget.queue;
    final entries = queue.entriesForGroup(widget.groupId);
    if (entries.length <= _previewCount) _expanded = false;
    if (entries.isEmpty) _reading = _ReadingMode.preview;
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
    if (group == null || !group.isLocal || group.id != entry.groupId) {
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
      final requestId = entry.request.assistantRequestId;
      final assistant =
          requestId == null ? null : ref.read(assistantTaskServiceProvider);
      if (assistant != null) {
        unawaited(assistant.markInterrupted(requestId!).catchError((Object _) {
          Logger.w('AssistantTask', 'task.receipt_update_failed');
        }));
      }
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
    final entries = widget.queue
        .entriesForGroup(widget.groupId)
        .where(
            (entry) => !entry.isPrimary || entry.stage != FollowUpStage.sending)
        .toList(growable: false);
    final duration = context.motionDuration(spec.core.motion.quick);
    ref.listen(scrollToLatestRequestProvider, (_, __) => _showLatest());
    final canSteer = entries.isNotEmpty && ref.watch(_canSteer);
    final content = entries.isEmpty
        ? const SizedBox.shrink()
        : _reading == _ReadingMode.compact
            ? Padding(
                padding: EdgeInsets.only(bottom: spec.core.spacing.xxs),
                child: _QueueSummary(
                  entries: entries,
                  onPressed: () =>
                      setState(() => _reading = _ReadingMode.revealed),
                ),
              )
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
    final line = media.textScaler.scale(14) * 1.4;
    final extent = math.max(_target, line + gap.xs);
    final budget = math.min(
        maxHeight - gap.xxs, math.max(_previewCount * extent, available * .45));
    final rows = (budget / extent).floor().clamp(1, 6);
    final overflow =
        math.max<int>(0, entries.length - math.min<int>(rows, _previewCount));
    final count = _expanded ? entries.length : entries.length - overflow;
    // A dedicated header keeps scrolling text clear of the fold affordance.
    // In preview, use the spare space above the first line instead.
    final header =
        overflow > 0 && (_expanded || line > 24) && budget >= extent + 24
            ? 24.0
            : 0.0;
    final height = math
        .min(budget, math.min(rows, count) * extent + header)
        .clamp(0.0, double.infinity);
    final inset = overflow > 0 && header == 0;
    // Center the glyphs slightly closer together inside disjoint 44pt targets.
    double rowOffset(int index) {
      if (_expanded || line > 24) return inset ? 10 : 0;
      final start = inset ? 10.0 : (count - 1) * 3.0;
      return start - index * 6.0;
    }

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
          offset: rowOffset(index),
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
          width: double.infinity,
          height: height,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              Positioned.fill(top: header, child: list),
              if (overflow > 0)
                _FoldButton(
                  overflow: overflow,
                  total: entries.length,
                  expanded: _expanded,
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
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
    final label = expanded ? '收起较早消息' : '展开更早的 $overflow 条消息';
    final control = Tooltip(
      message: label,
      child: InkWell(
        onTap: onPressed,
        excludeFromSemantics: true,
        highlightColor: Colors.transparent,
        borderRadius: BorderRadius.circular(spec.core.radius.pill),
        child: SizedBox(
          height: 22,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedRotation(
                  turns: expanded ? .5 : 0,
                  duration: context.motionDuration(motion.quick),
                  curve: motion.easeOut,
                  child: AppIcon(AppChatIcon.expand.icon,
                      size: AppChatIcon.expand.size,
                      optical: AppChatIcon.expand.optical,
                      color: spec.secondaryText),
                ),
                SizedBox(width: gap.xxs),
                Text(expanded ? '$total' : '+$overflow',
                    style: context.uiType(12,
                        color: spec.secondaryText, weight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
    // The lower part of the 44pt tap target shares the non-action text area.
    // Let long presses and list drags there continue to reach the preview.
    return Semantics(
      expanded: expanded,
      button: true,
      child: AppPressFeedback(
        shape: const StadiumBorder(),
        child: GestureDetector(
          key: const ValueKey('chat-follow-up-fold-target'),
          behavior: HitTestBehavior.translucent,
          onTap: onPressed,
          child: SizedBox(
            width: _target + gap.xs,
            height: _target,
            child: Align(alignment: Alignment.topCenter, child: control),
          ),
        ),
      ),
    );
  }
}

/// Keep the queue reachable during reading without obscuring the transcript.
class _QueueSummary extends StatelessWidget {
  const _QueueSummary({required this.entries, required this.onPressed});

  final List<PendingFollowUpRequest> entries;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final gap = spec.core.spacing;
    final active = entries.any((e) =>
        e.stage == FollowUpStage.adding || e.stage == FollowUpStage.sending);
    final warning = entries.any((e) =>
        e.stage == FollowUpStage.failed || e.stage == FollowUpStage.recovered);
    return Tooltip(
      message: '查看 ${entries.length} 条追加消息',
      child: AppPressFeedback(
        shape: const StadiumBorder(),
        child: Material(
          color: spec.structuredSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.pill),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('chat-follow-up-summary'),
            highlightColor: Colors.transparent,
            onTap: onPressed,
            child: SizedBox(
              height: _target,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: gap.lg),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (active)
                    ActionMark(
                        glyph: ActionGlyph.share,
                        running: true,
                        size: AppChatIcon.queued.size)
                  else
                    AppIcon(
                        warning
                            ? LucideIcons.circleAlert
                            : AppChatIcon.queued.icon,
                        size: AppChatIcon.queued.size,
                        color: warning
                            ? spec.workflowWarning
                            : spec.secondaryText),
                  SizedBox(width: gap.xs),
                  Text('${entries.length}',
                      style: context.uiText(AppTextRole.caption,
                          weight: FontWeight.w600)),
                  SizedBox(width: gap.xs),
                  AppIcon(AppChatIcon.expand.icon,
                      size: AppChatIcon.expand.size,
                      optical: AppChatIcon.expand.optical,
                      color: spec.secondaryText),
                ]),
              ),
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
    required this.offset,
    required this.onPromote,
    required this.onRestore,
    required this.onDismiss,
  });

  final PendingFollowUpRequest entry;
  final double offset;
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
          LucideIcons.check,
          '已加入本轮',
          spec.workflowSuccess
        ),
      FollowUpStage.sent => (
          LucideIcons.check,
          steer ? '已转到下一轮并发送' : '下一轮已发送',
          spec.workflowSuccess
        ),
      FollowUpStage.cancelled => (
          LucideIcons.ban,
          entry.isPrimary ? '发送已停止' : '追加已取消',
          spec.secondaryText
        ),
      FollowUpStage.failed => (
          LucideIcons.circleAlert,
          entry.isPrimary ? '发送失败' : '追加发送失败',
          spec.semantic.state.error
        ),
      FollowUpStage.recovered => (
          LucideIcons.rotateCcw,
          entry.isPrimary ? '上次发送待核对' : '上次追加待核对',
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
          SizedBox(width: gap.sm),
          Transform.translate(
              offset: Offset(0, offset),
              child: Tooltip(
                message: label,
                child: icon == null
                    ? ActionMark(
                        glyph: entry.stage == FollowUpStage.adding
                            ? ActionGlyph.write
                            : ActionGlyph.share,
                        running: true,
                        size: AppChatIcon.queued.size,
                      )
                    : AppIcon(icon, color: tint, size: AppChatIcon.queued.size),
              )),
          SizedBox(width: gap.xxs),
          Expanded(
            child: Transform.translate(
                offset: Offset(0, offset),
                child: Tooltip(
                  message: preview,
                  excludeFromSemantics: true,
                  child: Text(
                    preview,
                    style: context.uiType(14,
                        color: recoverable
                            ? spec.secondaryText
                            : spec.primaryText),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )),
          ),
          if (onPromote != null)
            _action(
                context,
                AppChatIcon.promote.label,
                AppIcon(AppChatIcon.promote.icon,
                    size: AppChatIcon.promote.size,
                    optical: AppChatIcon.promote.optical),
                onPromote!,
                highlighted: true),
          if (entry.canWithdraw || recoverable)
            _action(
                context,
                recoverable ? '放回输入框' : AppChatIcon.undo.label,
                AppIcon(AppChatIcon.undo.icon,
                    size: AppChatIcon.undo.size,
                    optical: AppChatIcon.undo.optical),
                onRestore),
          if (recoverable)
            _action(context, entry.isPrimary ? '移除发送记录' : '移除追加记录',
                const AppIcon(LucideIcons.x, size: AppIconSize.sm), onDismiss),
          if (!entry.canWithdraw && !recoverable) SizedBox(width: gap.md),
        ],
      ),
    );
  }

  Widget _action(
    BuildContext context,
    String label,
    Widget icon,
    VoidCallback onPressed, {
    bool highlighted = false,
  }) {
    final spec = AppThemeSpec.of(context);
    final foreground = highlighted ? spec.workflowRunning : spec.secondaryText;
    return AppPressFeedback(
      shape: const CircleBorder(),
      tintColor: foreground,
      child: IconButton(
        tooltip: label,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          fixedSize: const Size.square(_target),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: foreground,
        ).copyWith(overlayColor: AppPressFeedback.inklessOverlay(foreground)),
        padding: EdgeInsets.zero,
        icon: Transform.translate(
          offset: Offset(highlighted ? 6 : -2, offset),
          child: icon,
        ),
      ),
    );
  }
}
