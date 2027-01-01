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

/// Durable readback snapshot for one delegated assistant task.
class AssistantTaskResultDetail {
  const AssistantTaskResultDetail({
    required this.taskId,
    required this.title,
    required this.status,
    this.resultText,
    this.truncated = false,
    this.sources = const [],
    this.errorReason,
  });

  final int taskId;
  final String title;
  final String status;
  final String? resultText;
  final bool truncated;
  final List<String> sources;
  final String? errorReason;
}

/// Accepts an assignment under its stable call ID and rechecks ownership at commit.
typedef AssistantTaskDelegator = Future<AssistantTaskReceipt> Function({
  required String requestId,
  required String prompt,
  required LLMConfig model,
  bool includeAttachments,
  String? title,
  int? taskId,
  required bool Function() ownsExecution,
});

/// Reads recently touched tasks for the owning assistant home, newest first.
typedef AssistantTaskLister = Future<List<AssistantTaskSummary>> Function({
  required int limit,
});

/// Reads durable status and bounded final output for one owned assistant task.
typedef AssistantTaskResultReader = Future<AssistantTaskResultDetail?>
    Function({
  required int taskId,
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
            'includeAttachments': _includeAttachmentsArgument,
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
            'includeAttachments': _includeAttachmentsArgument,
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
    final allowedKeys = {'prompt', _targetArgument, 'includeAttachments'};
    if (arguments.keys.any((key) => !allowedKeys.contains(key))) return false;
    if (arguments.containsKey('includeAttachments') &&
        arguments['includeAttachments'] is! bool) {
      return false;
    }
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
        errorContextText:
            'Provide prompt, a valid $_targetArgument, and optional boolean includeAttachments.',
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
      if (rawArguments.containsKey('includeAttachments'))
        'includeAttachments': rawArguments['includeAttachments'] as bool,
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
    final includeAttachments =
        context.arguments['includeAttachments'] as bool? ?? true;
    final AssistantTaskReceipt receipt;
    try {
      receipt = await _delegate(
        requestId: requestId,
        prompt: prompt,
        model: execution.model,
        includeAttachments: includeAttachments,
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

/// Reads the durable status and bounded output of a delegated assistant task.
class GetAssistantTaskResultToolHandler extends ToolHandler {
  GetAssistantTaskResultToolHandler({
    required AssistantTaskResultReader readResult,
    required bool Function() ownsExecution,
  })  : _readResult = readResult,
        _ownsExecution = ownsExecution;

  static const name = 'get_assistant_task_result';

  /// Maximum number of Unicode scalars returned for a task's final answer.
  static const maxResultRunes = 4000;

  static const _maxSources = 8;
  static const _maxSourceTitleRunes = 160;
  static const _maxErrorReasonRunes = 300;

  final AssistantTaskResultReader _readResult;
  final bool Function() _ownsExecution;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Read task result',
        localizedTitle: LocalizedToolText(
          english: 'Read task result',
          chinese: '读取任务结果',
        ),
        descriptionForModel: _resultEnglish,
        localizedDescriptionForModel: LocalizedToolText(
          english: _resultEnglish,
          chinese: _resultChinese,
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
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
          },
          required: ['taskId'],
          additionalProperties: false,
        ),
      );

  bool _validArguments(Map<String, dynamic> arguments) {
    if (arguments.length != 1) return false;
    final taskId = arguments['taskId'];
    return taskId is int && taskId > 0;
  }

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    if (!_validArguments(rawArguments)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_assistant_task_result_lookup',
        errorSummary: '请提供有效的任务编号',
        errorContextText: 'Provide only a positive integer taskId.',
      );
    }
    return ToolArgumentResolution.valid({
      'taskId': rawArguments['taskId'],
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    bool ownsTurn() => _ownsCall(context) && _ownsExecution();
    if (!ownsTurn()) {
      return _failure(name, _ownerUnavailable, '当前对话已无法读取任务结果');
    }
    if (!_validArguments(context.arguments)) {
      return _failure(
        name,
        'invalid_assistant_task_result_lookup',
        '请提供有效的任务编号',
      );
    }
    final taskId = context.arguments['taskId'] as int;
    final AssistantTaskResultDetail? detail;
    try {
      detail = await _readResult(taskId: taskId);
    } catch (_) {
      return _failure(name, 'assistant_task_result_lookup_failed', '未能读取任务结果');
    }
    if (!ownsTurn()) {
      return _failure(name, _ownerUnavailable, '当前对话已无法读取任务结果');
    }
    if (detail == null) {
      return _failure(name, 'assistant_task_not_found', '未找到对应的助手任务');
    }
    if (detail.taskId != taskId ||
        !_validTitle(detail.title) ||
        !_validStatus(detail.status)) {
      return _failure(name, 'assistant_task_result_lookup_failed', '未能读取任务结果');
    }

    String? resultText;
    var truncated = detail.truncated;
    final rawResult = detail.resultText?.trim();
    if (rawResult != null && rawResult.isNotEmpty) {
      final bounded = _boundRunes(rawResult, maxResultRunes);
      resultText = bounded.text;
      truncated = truncated || bounded.truncated;
    }

    final sources = <String>[];
    for (final source in detail.sources.take(_maxSources)) {
      final trimmed = source.trim();
      if (trimmed.isEmpty) continue;
      sources.add(_boundRunes(trimmed, _maxSourceTitleRunes).text);
    }

    final rawError = detail.errorReason?.trim();
    final errorReason = rawError == null || rawError.isEmpty
        ? null
        : _boundRunes(rawError, _maxErrorReasonRunes).text;

    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: _summaryForStatus(detail.status),
      data: {
        'taskId': detail.taskId,
        'title': detail.title.trim(),
        'status': detail.status.trim(),
        if (resultText != null) 'resultText': resultText,
        'truncated': truncated,
        if (sources.isNotEmpty) 'sources': sources,
        if (errorReason != null) 'errorReason': errorReason,
      },
    );
  }

  static String _summaryForStatus(String status) => switch (status) {
        'completed' => '已读取任务结果',
        'failed' => '已读取任务失败状态',
        'interrupted' => '已读取任务中断状态',
        'awaitingUser' => '任务正在等待用户回复',
        'running' || 'queued' => '任务尚未完成',
        _ => '已读取任务状态',
      };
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

({String text, bool truncated}) _boundRunes(String raw, int limit) {
  final runes = raw.runes.take(limit + 1).toList(growable: false);
  if (runes.length <= limit) return (text: raw, truncated: false);
  return (text: String.fromCharCodes(runes.take(limit)), truncated: true);
}

const _promptArgument = ToolArgumentProperty.string(
  description: 'Full work instructions or follow-up, up to 8000 characters.',
  localizedDescription: LocalizedToolText(
    english: 'Full work instructions or follow-up, up to 8000 characters.',
    chinese: '完整的任务指令或后续要求，最多 8000 字。',
  ),
);

const _includeAttachmentsArgument = ToolArgumentProperty(
  type: 'boolean',
  description:
      'Whether to forward images and documents attached to the current user turn (default true). Set false only if the delegated work does not need them.',
  localizedDescription: LocalizedToolText(
    english:
        'Whether to forward images and documents attached to the current user turn (default true). Set false only if the delegated work does not need them.',
    chinese: '是否把当前轮次用户附加的图片和文档一并交给任务会话（默认 true）。仅在任务不需要这些附件时设为 false。',
  ),
);

const _delegateEnglish =
    'Answer quick questions directly in this conversation. Delegate independent '
    'new work that benefits from running separately, or new work the user '
    'explicitly hands off. Use a separate call for each new assignment. Supply '
    'title and prompt, including relevant instructions and user-supplied text. '
    'Current-turn image and document attachments are forwarded automatically '
    'unless includeAttachments is set to false. Delegated task conversations '
    'reuse normal local chat capabilities (web research, visualizations and '
    'apps, image generation, workspace files, skills, subagents, calendar, and '
    'enabled MCP tools) under existing approval policies; actions needing '
    'confirmation pause and notify the user. For scheduled future starts, use '
    'create_personal_task when available. Use continue_assistant_task for '
    'existing tasks. A receipt confirms acceptance only. After a task finishes, '
    'use get_assistant_task_result to read its output and synthesize results '
    'across tasks.';
const _delegateChinese = '简短问题在当前对话直接回答。适合独立执行的新工作或用户明确交办的新工作可以委派，每项调用一次。'
    '提供 title 和 prompt，将相关指令与用户提供的文本写入 prompt。除非显式将 includeAttachments 设为 false，'
    '当前轮次的图片和文档附件会自动一并传递给任务会话。后台任务复用普通本地对话的全部工具能力'
    '（网页调研、可视化与小应用、生图、工作区文件、Skill、子任务、日历及已启用 MCP），并沿用现有审批策略，'
    '需要确认的操作会挂起并通知用户。定时或周期启动的工作在可用时走 create_personal_task。'
    '跟进已有任务使用 continue_assistant_task。回执只确认已接收。'
    '任务完成后，可用 get_assistant_task_result 读取输出并综合多项任务结果。';

const _continueEnglish =
    'Follow up on an existing assistant task. Resolve its exact ID from a receipt '
    'or list_assistant_tasks, and ask only if the target remains ambiguous. '
    'Send taskId and the follow-up instructions in prompt. Current-turn image '
    'and document attachments are forwarded automatically unless '
    'includeAttachments is set to false. The target has its own prior context '
    'and reuses normal local chat capabilities under existing approval policies. '
    'A receipt confirms acceptance only. Use get_assistant_task_result if you '
    'need to inspect a task\'s latest outcome before or after following up.';
const _continueChinese = '跟进已有助手任务。先从回执或 list_assistant_tasks 确定准确任务 ID，'
    '仍无法辨认时再询问。提供 taskId 和包含补充要求的 prompt。除非将 includeAttachments 设为 false，'
    '当前轮次的图片和文档附件会自动传递。目标任务有独立历史并复用普通本地对话的工具与审批能力。回执只确认已接收。'
    '如需在跟进前后查看任务的最新结果，可使用 get_assistant_task_result。';

const _listEnglish =
    'Read titles, IDs and statuses for recently touched tasks in this assistant '
    'home. Use this to check task progress or resolve task IDs before calling '
    'continue_assistant_task or get_assistant_task_result. Use an exact task ID '
    'for updates or result reads, and ask only if the intended task remains '
    'unclear. A missing entry in this bounded list does not prove that a task '
    'was never created.';
const _listChinese = '读取当前助手主页最近的任务标题、ID 与状态。用于查看任务进度，或在调用 '
    'continue_assistant_task、get_assistant_task_result 前确定准确任务 ID。'
    '用准确任务 ID 跟进或读取结果，仍无法辨认时再询问。列表有数量上限，缺少条目无法证明任务从未创建。';

const _resultEnglish =
    'Read the durable status and bounded final output of a delegated assistant '
    'task by exact taskId. Use this to inspect completed or failed tasks, report '
    'outcomes to the user, or synthesize results across multiple tasks. Resolve '
    'unknown IDs with list_assistant_tasks first. Returned output is bounded and '
    'may be truncated; for tasks still running or awaiting user input, report '
    'the current status rather than guessing results.';
const _resultChinese =
    '按准确 taskId 读取已交办助手任务的持久状态和有界最终结果。用于查看已完成或失败的任务、向用户汇报结果，'
    '或综合多项任务的产出。未知编号先用 list_assistant_tasks 查询。返回输出有长度上限，可能被截断；'
    '若任务仍在运行或等待用户输入，请如实说明当前状态而不要猜测结果。';
