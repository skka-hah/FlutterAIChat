import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../../providers/assistant_task_providers.dart';
import '../../providers/chat_collection_providers.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_theme_context.dart';
import '../assistant_tasks_panel.dart';

/// Shows the retained task receipt from the assistant's own conversation.
class AssistantTaskToolUiRenderer extends ToolUiRenderer
    implements ToolDeliveryRenderer {
  const AssistantTaskToolUiRenderer();

  static const _toolNames = {
    'delegate_assistant_task',
    'continue_assistant_task',
  };

  @override
  bool supportsResult(String toolName) => _toolNames.contains(toolName.trim());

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
    final toolName = result.toolName.trim();
    if (!_toolNames.contains(toolName) ||
        result.status != ToolExecutionStatus.success) {
      return null;
    }
    final data = result.data;
    final taskId = data['taskId'];
    final title = data['title'];
    final queued = data['queued'];
    if (taskId is! int ||
        taskId <= 0 ||
        title is! String ||
        title.trim().isEmpty ||
        queued is! bool) {
      return null;
    }
    final preview = data['resultPreview'];
    final trimmedPreview =
        preview is String && preview.trim().isNotEmpty ? preview.trim() : null;
    final payload = sourceMessage?.payloadJson;
    final sourceData = payload?['data'];
    final hasSource = sourceMessage?.id != null &&
        sourceMessage?.isAssistant == true &&
        sourceMessage?.contentType == MessageContentType.toolResult &&
        payload?['toolName'] == toolName &&
        payload?['status'] == ToolExecutionStatus.success.name &&
        sourceData is Map &&
        sourceData['taskId'] == taskId;
    return _AssistantTaskReceipt(
      key:
          hasSource ? ValueKey(('assistant-receipt', sourceMessage!.id)) : null,
      taskId: taskId,
      title: title.trim(),
      queued: queued,
      hasSource: hasSource,
      resultPreview: trimmedPreview,
    );
  }
}

class _AssistantTaskReceipt extends ConsumerStatefulWidget {
  const _AssistantTaskReceipt({
    super.key,
    required this.taskId,
    required this.title,
    required this.queued,
    required this.hasSource,
    this.resultPreview,
  });

  final int taskId;
  final String title;
  final bool queued;
  final bool hasSource;
  final String? resultPreview;

  @override
  ConsumerState<_AssistantTaskReceipt> createState() =>
      _AssistantTaskReceiptState();
}

class _AssistantTaskReceiptState extends ConsumerState<_AssistantTaskReceipt> {
  bool _opening = false;

  Future<void> _openTask(int assistantGroupId) async {
    final group = ref.read(currentGroupProvider);
    if (_opening ||
        ModalRoute.isCurrentOf(context) != true ||
        group?.isLocal != true ||
        group?.id != assistantGroupId ||
        ref.read(assistantHomeGroupIdProvider) != assistantGroupId) {
      return;
    }
    final taskId = widget.taskId;
    final messenger = ScaffoldMessenger.of(context);
    _opening = true;
    try {
      if (await ref.read(assistantTaskNavigatorProvider).openTask(taskId)) {
        return;
      }
    } catch (_) {
      // Keep the receipt readable if the target could not be loaded.
    } finally {
      _opening = false;
    }
    if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(
        content: Text('暂时无法打开任务'),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupId = ref.watch(currentGroupProvider.select(
      (group) => group?.isLocal == true ? group?.id : null,
    ));
    final homeId = ref.watch(assistantHomeGroupIdProvider);
    final isSource = widget.hasSource && groupId != null && groupId == homeId;
    final saved =
        isSource ? ref.watch(assistantTaskViewProvider(widget.taskId)) : null;
    final view = saved?.valueOrNull;
    final canOpen = groupId != null && view?.task.assistantGroupId == groupId;
    final spec = context.appThemeSpec;
    return Material(
      color: spec.structuredSurface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: spec.divider),
        borderRadius: BorderRadius.circular(spec.core.radius.md),
      ),
      clipBehavior: Clip.antiAlias,
      child: AssistantTaskRow(
        title: view?.task.title ?? widget.title,
        status: view?.status,
        resultPreview:
            assistantTaskResultPreview(view) ?? widget.resultPreview,
        receiptStatus: saved?.hasValue == true && view == null
            ? '任务已不可用'
            : widget.queued
                ? '已排队'
                : '已委派',
        onTap: canOpen ? () => _openTask(groupId) : null,
      ),
    );
  }
}
