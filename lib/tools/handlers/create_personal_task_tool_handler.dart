import '../../models/chat_message.dart';
import '../../models/personal_task.dart';
import '../../models/skill/bundled_skill.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/agent_run_manager.dart';
import '../../services/personal_task_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Saves a task under the identity of its conversation tool step.
typedef PersonalTaskScheduler = Future<PersonalTask> Function({
  required String title,
  required String prompt,
  required DateTime runAt,
  required String requestId,
});

/// Schedules a one-time, text-only AI task from the active local conversation.
class CreatePersonalTaskToolHandler extends ToolHandler {
  CreatePersonalTaskToolHandler({
    required PersonalTaskScheduler schedule,
    required bool Function() ownsExecution,
  })  : _schedule = schedule,
        _ownsExecution = ownsExecution;

  static const name = 'create_personal_task';

  final PersonalTaskScheduler _schedule;
  final bool Function() _ownsExecution;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Schedule Personal Task',
        localizedTitle: LocalizedToolText(
          english: 'Schedule Personal Task',
          chinese: '安排个人任务',
        ),
        descriptionForModel: _descriptionEnglish,
        localizedDescriptionForModel: LocalizedToolText(
          english: _descriptionEnglish,
          chinese: _descriptionChinese,
        ),
        supportedPlatforms: ['android'],
        requiredPreinstalledSkillId: personalTaskSkillId,
        argumentSchema: ToolArgumentSchema(
          properties: {
            'title': ToolArgumentProperty.string(
              description: 'A short task name, up to 120 characters.',
              localizedDescription: LocalizedToolText(
                english: 'A short task name, up to 120 characters.',
                chinese: '简短的任务名称，最多 120 字。',
              ),
            ),
            'prompt': ToolArgumentProperty.string(
              description:
                  'The full standalone execution instructions and supplied text, up to 8000 characters. The scheduled model sees this text only.',
              localizedDescription: LocalizedToolText(
                english:
                    'The full standalone execution instructions and supplied text, up to 8000 characters. The scheduled model sees this text only.',
                chinese: '完整的独立执行指令和用户提供的文本，最多 8000 字。任务执行时只读取这段文本。',
              ),
            ),
            'runAt': ToolArgumentProperty.string(
              description:
                  'Earliest start time as a complete ISO 8601 date and time with Z or a numeric UTC offset. Use the string now for an explicitly requested immediate personal task.',
              localizedDescription: LocalizedToolText(
                english:
                    'Earliest start time as a complete ISO 8601 date and time with Z or a numeric UTC offset. Use the string now for an explicitly requested immediate personal task.',
                chinese:
                    '最早开始时间，填带 Z 或数字 UTC 偏移的 ISO 8601 日期与时间。用户明确要求立即执行个人任务时填 now。',
              ),
            ),
          },
          required: ['title', 'prompt', 'runAt'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final title = rawArguments['title'];
    final prompt = rawArguments['prompt'];
    final rawTime = rawArguments['runAt'];
    if (title is! String || !_validTitle(title.trim())) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_task_title',
        errorSummary: '请输入 1–120 个字的任务名称',
      );
    }
    if (prompt is! String || !_validPrompt(prompt)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_task_prompt',
        errorSummary: '请输入最多 8000 字的任务文本',
      );
    }
    final runAt = rawTime == 'now' ? now : _parseTime(rawTime);
    if (runAt == null || runAt.isBefore(now)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_task_run_at',
        errorSummary: '请选择有效的未来时间，或明确安排立即执行',
      );
    }
    if (!_ownsExecution()) {
      return ToolArgumentResolution.invalid(
        errorCode: 'personal_task_owner_unavailable',
        errorSummary: '当前对话已无法安排任务',
      );
    }
    return ToolArgumentResolution.valid({
      'title': title.trim(),
      'prompt': prompt,
      'runAt': runAt.toUtc().toIso8601String(),
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final requestId = context.callId;
    final execution = context.localAgentExecution;
    if (requestId == null ||
        requestId.isEmpty ||
        execution == null ||
        execution.run.groupId != context.groupId ||
        execution.run.turnId != execution.turnId ||
        execution.run.phase != AgentRunPhase.running ||
        execution.run.isCancellationRequested ||
        !_ownsExecution()) {
      return _failure('personal_task_owner_unavailable', '当前对话已无法安排任务');
    }
    final arguments = context.arguments;
    final title = arguments['title'];
    final prompt = arguments['prompt'];
    final runAt = _parseTime(arguments['runAt']);
    if (title is! String ||
        !_validTitle(title) ||
        prompt is! String ||
        !_validPrompt(prompt) ||
        runAt == null) {
      return _failure('invalid_personal_task_plan', '任务计划无效');
    }
    if (!runAt.add(PersonalTaskService.executionWindow).isAfter(context.now)) {
      return _failure('personal_task_window_expired', '任务执行窗口已过，请重新安排');
    }

    final PersonalTask task;
    try {
      task = await _schedule(
        title: title,
        prompt: prompt,
        runAt: runAt,
        requestId: requestId,
      );
    } catch (_) {
      return _failure('personal_task_schedule_failed', '未能安排个人任务');
    }
    final acknowledged = task.enqueuedAt != null;
    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: acknowledged ? '个人任务已安排' : '个人任务已保存，等待系统确认',
      // The chat card uses the receipt and reads instructions from the task.
      data: {
        'taskId': task.id,
        'title': task.title,
        'runAt': task.runAt.toUtc().toIso8601String(),
        'expiresAt': task.expiresAt.toUtc().toIso8601String(),
        'scheduleStatus': acknowledged ? 'scheduled' : 'awaiting_scheduler',
      },
    );
  }
}

bool _validTitle(String title) =>
    title.isNotEmpty && title.length <= PersonalTaskService.maxTitleLength;

bool _validPrompt(String prompt) =>
    prompt.trim().isNotEmpty &&
    prompt.length <= PersonalTaskService.maxPromptLength;

ToolResult _failure(String code, String summary) => ToolResult(
      toolName: CreatePersonalTaskToolHandler.name,
      status: ToolExecutionStatus.failure,
      summary: summary,
      errorMessage: code,
      data: {'reason': code},
    );

// DateTime.tryParse accepts overflowing dates and local times without offsets.
// Check the wall time first so a typo cannot silently change the saved instant.
final _explicitTime = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(?:[01]\d|2[0-3]):[0-5]\d'
  r'(?::[0-5]\d(?:\.\d{1,6})?)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);

DateTime? _parseTime(Object? value) {
  if (value is! String) return null;
  final match = _explicitTime.firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime.utc(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return DateTime.tryParse(value);
}

const _descriptionEnglish =
    'Save and schedule one background AI task when the user explicitly asks '
    'the app to do that work once. Use a separate call for each task. '
    'Ask for missing timing or materials before scheduling. Recurrence is '
    'unsupported. Each result reports whether Android acknowledged the schedule.';
const _descriptionChinese = '用户明确要求应用在后台完成一次工作时，保存并安排这项 AI 任务。'
    '多项任务分别调用。时间或必要材料缺失时先询问。当前仅支持单次任务。每条回执报告 Android 是否已确认排程。';
