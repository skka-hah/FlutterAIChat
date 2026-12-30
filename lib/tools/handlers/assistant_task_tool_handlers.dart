import '../../models/chat_message.dart';
import '../../models/llm/llm_config.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/agent_run_manager.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Acknowledges an accepted assignment without claiming it has run.
class AssistantTaskReceipt {
  const AssistantTaskReceipt({
    required this.taskId,
    required this.title,
    required this.queued,
  });

  /// Stable identifier of the task conversation.
  final int taskId;

  /// Display title of the task.
  final String title;

  /// Whether prior work in this task must settle before the assignment starts.
  final bool queued;
}

/// Describes the latest known state of a task owned by the assistant home.
class AssistantTaskSummary {
  const AssistantTaskSummary({
    required this.taskId,
    required this.title,
    required this.status,
  });

  /// Stable identifier to use when continuing the exact task.
  final int taskId;

  /// Display title, without the task's instructions or results.
  final String title;

  /// Current state from the owning task record.
  final String status;
}

/// Accepts an assignment under its stable call ID and rechecks ownership at commit.
typedef AssistantTaskDelegator = Future<AssistantTaskReceipt> Function({
  required String requestId,
  required String prompt,
  required LLMConfig model,
  String? title,
  int? taskId,
  required bool Function() ownsExecution,
});

/// Reads recently touched tasks for the owning assistant home, newest first.
typedef AssistantTaskLister = Future<List<AssistantTaskSummary>> Function({
  required int limit,
});

/// Enqueues independent work in a new assistant task.
class DelegateAssistantTaskToolHandler extends _AssistantTaskAssignmentHandler {
  DelegateAssistantTaskToolHandler({
    required super.delegate,
    required super.ownsExecution,
  }) : super(targetArgument: 'title');

  static const name = 'delegate_assistant_task';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Delegate task',
        localizedTitle:
            LocalizedToolText(english: 'Delegate task', chinese: '交办任务'),
        descriptionForModel: _delegateEnglish,
        localizedDescriptionForModel: LocalizedToolText(
          english: _delegateEnglish,
          chinese: _delegateChinese,
        ),
        supportedPlatforms: _platforms,
        argumentSchema: ToolArgumentSchema(
          properties: {
            'title': ToolArgumentProperty.string(
              description: 'Title for new work, up to 120 characters.',
              localizedDescription: LocalizedToolText(
                english: 'Title for new work, up to 120 characters.',
                chinese: '新任务标题，最多 120 字。',
              ),
            ),
            'prompt': _promptArgument,
          },
          required: ['title', 'prompt'],
          additionalProperties: false,
        ),
      );
}

/// Enqueues more work in an existing assistant task by exact ID.
class ContinueAssistantTaskToolHandler extends _AssistantTaskAssignmentHandler {
  ContinueAssistantTaskToolHandler({
    required super.delegate,
    required super.ownsExecution,
  }) : super(targetArgument: 'taskId');

  static const name = 'continue_assistant_task';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Continue task',
        localizedTitle:
            LocalizedToolText(english: 'Continue task', chinese: '继续任务'),
        descriptionForModel: _continueEnglish,
        localizedDescriptionForModel: LocalizedToolText(
          english: _continueEnglish,
          chinese: _continueChinese,
        ),
        supportedPlatforms: _platforms,
        argumentSchema: ToolArgumentSchema(
          properties: {
            'taskId': ToolArgumentProperty.integer(
              description: 'Exact ID from the receipt or recent task list.',
              localizedDescription: LocalizedToolText(
                english: 'Exact ID from the receipt or recent task list.',
                chinese: '从回执或最近任务列表取得的准确任务 ID。',
              ),
            ),
            'prompt': _promptArgument,
          },
          required: ['taskId', 'prompt'],
          additionalProperties: false,
        ),
      );
}

abstract class _AssistantTaskAssignmentHandler extends ToolHandler {
  _AssistantTaskAssignmentHandler({
    required AssistantTaskDelegator delegate,
    required bool Function() ownsExecution,
    required String targetArgument,
  })  : _delegate = delegate,
        _ownsExecution = ownsExecution,
        _targetArgument = targetArgument;

  final AssistantTaskDelegator _delegate;
  final bool Function() _ownsExecution;
  final String _targetArgument;

  bool _validDestination(Map<String, dynamic> arguments) {
    if (arguments.length != 2) return false;
    final target = arguments[_targetArgument];
    return _targetArgument == 'title'
        ? target is String && _validTitle(target.trim())
        : target is int && target > 0;
  }

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final prompt = rawArguments['prompt'];
    if (!_validPrompt(prompt)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_assistant_task_prompt',
        errorSummary: '请输入最多 8000 字的任务指令',
        errorContextText:
            'Provide non-empty work instructions up to 8000 characters.',
      );
    }
    if (!_validDestination(rawArguments)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_assistant_task_destination',
        errorSummary: '请提供有效的任务名称或编号',
        errorContextText: 'Provide only prompt and a valid $_targetArgument.',
      );
    }
    if (!_ownsExecution()) {
      return ToolArgumentResolution.invalid(
        errorCode: _ownerUnavailable,
        errorSummary: '当前对话已无法交办任务',
      );
    }
    return ToolArgumentResolution.valid({
      'prompt': prompt,
      _targetArgument: switch (rawArguments[_targetArgument]) {
        final String title => title.trim(),
        final target => target,
      },
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final name = definition.name;
    final requestId = context.callId;
    final execution = context.localAgentExecution;
    bool ownsTurn() => _ownsCall(context) && _ownsExecution();
    if (execution == null || requestId == null || !ownsTurn()) {
      return _failure(name, _ownerUnavailable, '当前对话已无法交办任务');
    }
    final prompt = context.arguments['prompt'];
    if (prompt is! String ||
        !_validPrompt(prompt) ||
        !_validDestination(context.arguments)) {
      return _failure(name, 'invalid_assistant_task_plan', '交办任务参数无效');
    }
    final taskId = context.arguments['taskId'] as int?;
    final title = (context.arguments['title'] as String?)?.trim();
    final AssistantTaskReceipt receipt;
    try {
      receipt = await _delegate(
        requestId: requestId,
        prompt: prompt,
        model: execution.model,
        title: title,
        taskId: taskId,
        ownsExecution: ownsTurn,
      );
    } catch (_) {
      return _unconfirmed(name);
    }
    if (receipt.taskId <= 0 ||
        (taskId != null && taskId != receipt.taskId) ||
        !_validTitle(receipt.title)) {
      return _unconfirmed(name);
    }
    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: receipt.queued ? '任务已进入队列' : '任务已接收',
      data: {
        'taskId': receipt.taskId,
        'title': receipt.title,
        'queued': receipt.queued,
      },
    );
  }

  ToolResult _unconfirmed(String name) => ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        summary: '未能确认任务已接收',
        errorMessage: 'assistant_task_acceptance_unconfirmed',
        data: const {'outcome': 'unconfirmed'},
      );
}

/// Looks up task identifiers using scoped, read-only task summaries.
class ListAssistantTasksToolHandler extends ToolHandler {
  ListAssistantTasksToolHandler({
    required AssistantTaskLister list,
    required bool Function() ownsExecution,
  })  : _list = list,
        _ownsExecution = ownsExecution;

  static const name = 'list_assistant_tasks';

  /// The maximum number of recent tasks exposed to the model in one lookup.
  static const limit = 20;

  final AssistantTaskLister _list;
  final bool Function() _ownsExecution;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Find assistant tasks',
        localizedTitle: LocalizedToolText(
          english: 'Find assistant tasks',
          chinese: '查找助手任务',
        ),
        descriptionForModel: _listEnglish,
        localizedDescriptionForModel: LocalizedToolText(
          english: _listEnglish,
          chinese: _listChinese,
        ),
        supportedPlatforms: _platforms,
        argumentSchema: ToolArgumentSchema(properties: {}),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    if (rawArguments.isNotEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_assistant_task_lookup',
        errorSummary: '查找助手任务无需参数',
        errorContextText: 'Use an empty object to list recent assistant tasks.',
      );
    }
    return ToolArgumentResolution.valid(const {});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    bool ownsTurn() => _ownsCall(context) && _ownsExecution();
    if (!ownsTurn()) {
      return _failure(name, _ownerUnavailable, '当前对话已无法查找任务');
    }
    if (context.arguments.isNotEmpty) {
      return _failure(name, 'invalid_assistant_task_lookup', '查找助手任务无需参数');
    }
    final List<AssistantTaskSummary> found;
    try {
      found = await _list(limit: limit);
    } catch (_) {
      return _failure(name, 'assistant_task_lookup_failed', '未能读取助手任务');
    }
    if (!ownsTurn()) {
      return _failure(name, _ownerUnavailable, '当前对话已无法查找任务');
    }
    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: '已查找最近的助手任务',
      data: {
        'tasks': [
          for (final task in found.take(limit))
            if (task.taskId > 0 &&
                _validTitle(task.title) &&
                _validStatus(task.status))
              {
                'taskId': task.taskId,
                'title': task.title,
                'status': task.status
              },
        ],
      },
    );
  }
}

const _platforms = ['android', 'ios', 'web', 'macos', 'windows', 'linux'];
const _ownerUnavailable = 'assistant_task_owner_unavailable';

bool _ownsCall(ToolExecutionContext context) {
  final execution = context.localAgentExecution;
  return context.callId?.trim().isNotEmpty == true &&
      execution != null &&
      execution.run.groupId == context.groupId &&
      execution.run.turnId == execution.turnId &&
      execution.run.phase == AgentRunPhase.running &&
      !execution.run.isCancellationRequested &&
      context.isCancellationRequested?.call() != true;
}

bool _validTitle(Object? value) =>
    value is String && value.trim().isNotEmpty && value.length <= 120;

bool _validPrompt(Object? value) =>
    value is String && value.trim().isNotEmpty && value.length <= 8000;

bool _validStatus(String value) =>
    value.trim().isNotEmpty && value.length <= 64;

ToolResult _failure(String name, String code, String summary) => ToolResult(
      toolName: name,
      status: ToolExecutionStatus.failure,
      summary: summary,
      errorMessage: code,
    );

const _promptArgument = ToolArgumentProperty.string(
  description: 'Full work instructions or follow-up, up to 8000 characters.',
  localizedDescription: LocalizedToolText(
    english: 'Full work instructions or follow-up, up to 8000 characters.',
    chinese: '完整的任务指令或后续要求，最多 8000 字。',
  ),
);

const _delegateEnglish =
    'Answer quick questions directly in this conversation. Delegate independent '
    'new work that benefits from running separately, or new work the user '
    'explicitly hands off. Use a separate call for each new assignment. Supply '
    'title and prompt, including relevant instructions and user-supplied text. '
    'New task conversations receive only the supplied text from this conversation. '
    'Background tasks can work with text and research the public web. Keep work '
    'that depends on attachments, external writes, or a scheduled start out of '
    'this tool. Use continue_assistant_task for existing tasks. A receipt '
    'confirms acceptance only.';
const _delegateChinese = '简短问题在当前对话直接回答。适合独立执行的新工作或用户明确交办的新工作可以委派，每项调用一次。'
    '提供 title 和 prompt，将相关指令与用户提供的文本写入 prompt。新任务从本对话仅收到这段文本。'
    '后台任务支持文本与公开网页调研。依赖附件、外部写操作或定时启动的工作请走相应能力。'
    '跟进已有任务使用 continue_assistant_task。回执只确认已接收。';

const _continueEnglish =
    'Follow up on an existing assistant task. Resolve its exact ID from a receipt '
    'or list_assistant_tasks, and ask only if the target remains ambiguous. '
    'Send taskId and the follow-up instructions in prompt. The target has its own '
    'prior context and receives only the supplied text from this conversation. '
    'Tasks support text and public web research. A receipt confirms acceptance only.';
const _continueChinese = '跟进已有助手任务。先从回执或 list_assistant_tasks 确定准确任务 ID，'
    '仍无法辨认时再询问。提供 taskId 和包含补充要求的 prompt。目标任务有独立历史，从本对话仅收到这段文本。'
    '任务支持文本与公开网页调研。回执只确认已接收。';

const _listEnglish =
    'Read titles, IDs and statuses for recently touched tasks in this assistant '
    'home. Use this to resolve older follow-ups when a receipt does not identify '
    'the target. Use an exact task ID for updates and ask only if the intended '
    'task remains unclear. A missing entry in this bounded list does not prove '
    'that a task was never created.';
const _listChinese = '读取当前助手主页最近的任务标题、ID 与状态。回执无法定位之前的跟进对象时用此工具查找。'
    '用准确任务 ID 跟进，仍无法辨认时再询问。列表有数量上限，缺少条目无法证明任务从未创建。';
