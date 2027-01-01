import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/personal_task.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../../providers/chat_collection_providers.dart';
import '../../providers/chat_dependency_providers.dart';
import '../../providers/personal_task_chat_delivery_provider.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../personal_task/personal_task_edit_sheet.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_press_feedback.dart';
import '../shared/app_surface.dart';

/// Delivers a scheduled task as a standalone receipt in the chat timeline.
class CreatePersonalTaskToolUiRenderer extends ToolUiRenderer
    implements ToolDeliveryRenderer {
  const CreatePersonalTaskToolUiRenderer();

  static const _toolName = 'create_personal_task';

  @override
  bool supportsResult(String toolName) => toolName.trim() == _toolName;

  @override
  bool supportsWorkflowStep(String toolName) => false;

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) =>
      null;

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    if (result.status != ToolExecutionStatus.success) return null;
    final data = result.data;
    final taskId = data['taskId'];
    final title = data['title'];
    final date = data['runAt'];
    final runAt = date is String ? DateTime.tryParse(date) : null;
    if (taskId is! int || taskId <= 0 || title is! String || runAt == null) {
      return null;
    }

    // Only the persisted tool message can authorize opening the saved plan.
    final payload = sourceMessage?.payloadJson;
    final sourceData = payload?['data'];
    final turnId = payload?['agentTurnId'];
    final stepId = payload?['stepId'];
    final hasSource = sourceMessage?.id != null &&
        sourceMessage?.isAssistant == true &&
        sourceMessage?.contentType == MessageContentType.toolResult &&
        payload?['toolName'] == _toolName &&
        payload?['status'] == ToolExecutionStatus.success.name &&
        sourceData is Map &&
        sourceData['taskId'] == taskId &&
        turnId is int &&
        turnId > 0 &&
        stepId is int &&
        stepId > 0;
    return _TaskReceiptCard(
      key: ValueKey(('personal-task-card', taskId)),
      taskId: taskId,
      title: title,
      runAt: runAt,
      recurrence: PersonalTaskRecurrence.fromStorage(data['recurrence']),
      turnId: hasSource ? turnId : null,
      stepId: hasSource ? stepId : null,
      scheduled: data['scheduleStatus'] == 'scheduled',
    );
  }
}

final _savedTaskProvider = FutureProvider.autoDispose
    .family<PersonalTask?, ChatPersonalTaskOrigin>((ref, origin) {
  ref.watch(personalTaskPublishedTurnProvider(origin.taskId));
  return ref.watch(personalTaskChatServiceProvider)?.loadChatTask(
        groupId: origin.groupId,
        taskId: origin.taskId,
        turnId: origin.turnId,
        stepId: origin.stepId,
      );
});

class _TaskReceiptCard extends ConsumerStatefulWidget {
  const _TaskReceiptCard({
    super.key,
    required this.taskId,
    required this.title,
    required this.runAt,
    required this.recurrence,
    required this.turnId,
    required this.stepId,
    required this.scheduled,
  });

  final int taskId;
  final String title;
  final DateTime runAt;
  final PersonalTaskRecurrence recurrence;
  final int? turnId;
  final int? stepId;
  final bool scheduled;

  @override
  ConsumerState<_TaskReceiptCard> createState() => _TaskReceiptCardState();
}

class _TaskReceiptCardState extends ConsumerState<_TaskReceiptCard> {
  bool _open = false;

  Future<void> _showDetails(ChatPersonalTaskOrigin origin) async {
    final service = ref.read(personalTaskChatServiceProvider);
    final group = ref.read(currentGroupProvider);
    if (service == null ||
        group?.isLocal != true ||
        group?.id != origin.groupId ||
        _open ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _open = true;
    try {
      await showAppBottomSheet<void>(
        context: context,
        mode: AppBottomSheetMode.adaptive,
        title: '个人任务',
        body: PersonalTaskEditSheet(
          origin: origin,
          service: service,
          onSaved: () {
            if (mounted) ref.invalidate(_savedTaskProvider(origin));
          },
        ),
      );
    } finally {
      _open = false;
      if (mounted) ref.invalidate(_savedTaskProvider(origin));
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ref.watch(currentGroupProvider.select(
      (group) => group?.isLocal == true ? group?.id : null,
    ));
    final hasService = ref.watch(personalTaskChatServiceProvider) != null;
    final turnId = widget.turnId;
    final stepId = widget.stepId;
    final origin =
        hasService && groupId != null && turnId != null && stepId != null
            ? (
                groupId: groupId,
                turnId: turnId,
                stepId: stepId,
                taskId: widget.taskId
              )
            : null;
    final saved = origin == null ? null : ref.watch(_savedTaskProvider(origin));
    final task = saved?.valueOrNull;
    final status = task != null
        ? personalTaskStatusLabel(task)
        : widget.scheduled
            ? '已安排'
            : '待调度';
    final date = (task?.runAt ?? widget.runAt).toLocal();
    final recurrence = task?.recurrence ?? widget.recurrence;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final shape = RoundedRectangleBorder(
      side: BorderSide(color: spec.divider),
      borderRadius: BorderRadius.circular(spec.core.radius.md),
    );
    final canOpen = origin != null;
    return Material(
      color: spec.structuredSurface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: canOpen,
        hint: canOpen ? '查看个人任务详情' : null,
        child: AppPressFeedback(
            pressedScale: 1,
            enabled: canOpen,
            shape: shape,
            child: InkWell(
              highlightColor: Colors.transparent,
              onTap: canOpen ? () => _showDetails(origin) : null,
              customBorder: shape,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      vertical: gap.sm, horizontal: gap.md),
                  child: Row(
                    spacing: gap.sm,
                    children: [
                      Icon(LucideIcons.calendarCheck,
                          size: 20, color: spec.secondaryText),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          spacing: gap.xxs,
                          children: [
                            Text(task?.title ?? widget.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.uiType(15,
                                    weight: FontWeight.w600)),
                            Wrap(
                              spacing: gap.xs,
                              runSpacing: gap.xxs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  '$status · ${personalTaskDayLabel(date)} ${personalTaskClockLabel(date)}',
                                  style: context.uiType(13,
                                      color: spec.secondaryText),
                                ),
                                AppBadge(
                                  label: recurrence.label,
                                  tone: recurrence.isRecurring
                                      ? AppBadgeTone.active
                                      : AppBadgeTone.neutral,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (canOpen)
                        Icon(LucideIcons.chevronRight,
                            size: 18, color: spec.secondaryText),
                    ],
                  ),
                ),
              ),
            )),
      ),
    );
  }
}
