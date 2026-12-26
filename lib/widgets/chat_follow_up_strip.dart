import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat/send_message_request.dart';
import '../providers/chat_providers.dart';
import '../services/follow_up_dispatch_queue.dart';
import '../theme/app_control_style.dart';
import '../theme/app_theme_spec.dart';
import 'animations/action_mark.dart';

/// A single, horizontally scrollable line of delivery states above the editor.
class ChatFollowUpStrip extends ConsumerWidget {
  const ChatFollowUpStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = ref.watch(currentGroupProvider);
    if (group == null) return const SizedBox.shrink();
    final id = group.id;
    final queue = id == null
        ? ref.watch(draftFollowUpDispatchQueueProvider(group.createdAt))
        : ref.watch(followUpDispatchQueueProvider(id));
    final motion = AppThemeSpec.of(context).core.motion;
    return ListenableBuilder(
      key: ObjectKey(queue),
      listenable: queue,
      builder: (context, _) {
        final entries = queue.entriesForGroup(id);
        final content = entries.isEmpty
            ? const SizedBox.shrink()
            : LayoutBuilder(builder: (context, constraints) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    children: [
                      for (final entry in entries)
                        _Receipt(
                          key: ObjectKey(entry),
                          queue: queue,
                          entry: entry,
                          maxWidth: constraints.maxWidth,
                        ),
                    ],
                  ),
                );
              });
        final duration = context.motionDuration(motion.quick);
        if (duration == Duration.zero) return content;
        return AnimatedSize(
          duration: duration,
          curve: motion.easeOut,
          child: content,
        );
      },
    );
  }
}

class _Receipt extends ConsumerStatefulWidget {
  const _Receipt({
    super.key,
    required this.queue,
    required this.entry,
    required this.maxWidth,
  });

  final FollowUpDispatchQueue queue;
  final PendingFollowUpRequest entry;
  final double maxWidth;

  @override
  ConsumerState<_Receipt> createState() => _ReceiptState();
}

class _ReceiptState extends ConsumerState<_Receipt> {
  Timer? _dismiss;

  @override
  void dispose() {
    _dismiss?.cancel();
    super.dispose();
  }

  void _recover() {
    final entry = widget.entry;
    final group = ref.read(currentGroupProvider);
    if (group == null || group.id != entry.groupId) return;
    final queue = group.id == null
        ? ref.read(draftFollowUpDispatchQueueProvider(group.createdAt))
        : ref.read(followUpDispatchQueueProvider(group.id!));
    if (!identical(queue, widget.queue)) return;
    final draft = ref.read(activeComposerDraftProvider);
    if (draft.text.text.isNotEmpty ||
        draft.document.nodes.isNotEmpty ||
        ref.read(composerAttachmentsProvider).isNotEmpty ||
        (ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
            false)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('请先处理输入框中的内容')));
      return;
    }
    draft.text.text = entry.request.text;
    ref.read(composerAttachmentsProvider.notifier).state =
        entry.request.attachments;
    queue.dismiss(entry);
    ref.read(focusNodeProvider).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final spacing = spec.core.spacing;
    final entry = widget.entry;
    final request = entry.request;
    final steer = request.dispatchMode == SendMessageDispatchMode.steer;
    final recoverable = entry.stage == FollowUpStage.recovered ||
        entry.stage == FollowUpStage.failed ||
        entry.stage == FollowUpStage.cancelled;
    final (icon, label) = switch (entry.stage) {
      FollowUpStage.waiting => (Icons.schedule_rounded, '补充待处理'),
      FollowUpStage.queued => (
          Icons.playlist_add_rounded,
          steer ? '已转入下一轮' : '已排到下一轮'
        ),
      FollowUpStage.adding => (null, '正在加入本轮'),
      FollowUpStage.sending => (null, '下一轮待发送'),
      FollowUpStage.included => (Icons.done_rounded, '已加入本轮'),
      FollowUpStage.sent => (
          Icons.done_rounded,
          steer ? '已转到下一轮并发送' : '下一轮已发送'
        ),
      FollowUpStage.cancelled => (Icons.block_rounded, '追加已取消'),
      FollowUpStage.failed => (Icons.error_outline_rounded, '追加发送失败'),
      FollowUpStage.recovered => (Icons.history_rounded, '上次追加待核对'),
    };
    if (entry.stage == FollowUpStage.included ||
        entry.stage == FollowUpStage.sent) {
      _dismiss ??= Timer(const Duration(seconds: 4), () {
        widget.queue.dismiss(entry);
      });
    }

    final preview = request.text.trim().isEmpty
        ? '${request.attachments.length} 个附件'
        : request.text.trim();
    final color = entry.stage == FollowUpStage.failed
        ? Theme.of(context).colorScheme.error
        : spec.secondaryText;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        margin: EdgeInsets.only(bottom: spacing.xxs),
        padding: EdgeInsets.only(left: spacing.sm),
        decoration: BoxDecoration(
          color: spec.userBubbleSurface,
          borderRadius: BorderRadius.circular(spec.core.radius.md),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null)
              Icon(icon, color: color, size: 15)
            else
              ActionMark(
                glyph: entry.stage == FollowUpStage.adding
                    ? ActionGlyph.write
                    : ActionGlyph.share,
                running: true,
                size: 15,
              ),
            SizedBox(width: spacing.xxs),
            Flexible(
              child: Text.rich(
                TextSpan(text: label, children: [
                  TextSpan(
                      text: '  $preview',
                      style: context.uiType(12, color: color)),
                ]),
                style:
                    context.uiType(12, color: color, weight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (recoverable)
              IconButton(
                tooltip: '放回输入框',
                icon: const Icon(Icons.undo_rounded),
                iconSize: 17,
                visualDensity: VisualDensity.compact,
                onPressed: _recover,
              ),
            if (recoverable || entry.canWithdraw)
              IconButton(
                tooltip: recoverable ? '移除追加记录' : '撤回追加',
                icon: const Icon(Icons.close_rounded),
                iconSize: 17,
                visualDensity: VisualDensity.compact,
                onPressed: recoverable
                    ? () => widget.queue.dismiss(entry)
                    : () => widget.queue.withdraw(entry),
              )
            else
              SizedBox(width: spacing.sm, height: 36),
          ],
        ),
      ),
    );
  }
}
