import '../../models/agent/read_only_subagent.dart';
import '../../models/chat_event.dart';
import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/agent_run_manager.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Starts independent, scoped readers and returns their receipts to one turn.
class DelegateReadonlyToolHandler extends ToolHandler {
  DelegateReadonlyToolHandler({
    required AgentRunManager manager,
    required Future<int> Function() maxParallel,
    required Future<ReadOnlySubagentResult> Function(
            ToolExecutionContext parent,
            AgentRun child,
            ReadOnlySubagentTask task)
        runChild,
  })  : _manager = manager,
        _maxParallel = maxParallel,
        _runChild = runChild;

  static const name = 'delegate_readonly';
  static const _maxTasks = 2;
  static const _maxPaths = 4;

  final AgentRunManager _manager;
  final Future<int> Function() _maxParallel;
  final Future<ReadOnlySubagentResult> Function(
      ToolExecutionContext, AgentRun, ReadOnlySubagentTask) _runChild;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Delegate read-only work',
        localizedTitle: LocalizedToolText(
            english: 'Delegate read-only work', chinese: '委派只读子任务'),
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        descriptionForModel: _english,
        localizedDescriptionForModel:
            LocalizedToolText(english: _english, chinese: _chinese),
        argumentSchema: ToolArgumentSchema(properties: {
          'tasks': ToolArgumentProperty(
            type: 'array',
            description: 'One or two independent assignments ready to run.',
            minItems: 1,
            maxItems: _maxTasks,
            items: ToolArgumentProperty(
              type: 'object',
              description: 'One read-only assignment with everything it needs.',
              required: ['goal', 'paths'],
              additionalProperties: false,
              properties: {
                'goal': ToolArgumentProperty.string(
                    description:
                        'Independent objective, up to 400 characters.'),
                'context': ToolArgumentProperty.string(
                    description:
                        'Optional relevant facts, up to 1200 characters.'),
                'paths': ToolArgumentProperty(
                  type: 'array',
                  description:
                      'Exact absolute agent file paths in the current workspace.',
                  maxItems: _maxPaths,
                  items: ToolArgumentProperty.string(
                      description: 'Existing workspace file path.'),
                ),
              },
            ),
          ),
        }, required: [
          'tasks'
        ]),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    const error = 'Provide one or two independent tasks with a bounded goal, '
        'optional context, and up to four exact absolute workspace file paths.';
    ToolArgumentResolution invalid() => ToolArgumentResolution.invalid(
          errorCode: 'invalid_subagent_tasks',
          errorSummary: '子任务参数无效',
          errorContextText: error,
        );
    final tasks = rawArguments['tasks'];
    if (tasks is! List || tasks.isEmpty || tasks.length > _maxTasks) {
      return invalid();
    }
    final normalized = <Map<String, dynamic>>[];
    for (final task in tasks) {
      if (task is! Map) return invalid();
      final goal = task['goal'];
      final context = task['context'] ?? '';
      final paths = task['paths'];
      if (goal is! String ||
          goal.trim().isEmpty ||
          goal.length > 400 ||
          context is! String ||
          context.length > 1200 ||
          paths is! List ||
          paths.length > _maxPaths ||
          !paths.every((path) =>
              path is String &&
              path.startsWith('/workspaces/') &&
              path.length <= 320 &&
              !path.contains(RegExp(r'[\x00\r\n]')))) {
        return invalid();
      }
      normalized.add({
        'goal': goal.trim(),
        'context': context.trim(),
        'paths': paths.cast<String>().toSet().toList()
      });
    }
    return ToolArgumentResolution.valid({'tasks': normalized});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final execution = context.localAgentExecution;
    final workspace = context.workspace;
    bool ownsTurn() =>
        execution != null &&
        identical(_manager.mainTurnForGroup(context.groupId), execution.run) &&
        execution.run.turnId == execution.turnId &&
        !execution.run.isCancellationRequested;
    if (execution == null ||
        !ownsTurn() ||
        workspace == null ||
        context.hostAdapters.fileTools == null) {
      return _failure('subagent_unavailable', '当前执行无法启动只读子任务');
    }
    final alreadyStarted = context.currentTurnEvents.any((event) =>
        (event.eventType == ChatEventType.toolResult ||
            event.eventType == ChatEventType.toolError) &&
        event.payloadJson?['toolName'] == name &&
        (event.payloadJson?['data'] as Map?)?['delegationStarted'] == true);
    if (alreadyStarted) return _failure('subagent_turn_limit', '本轮已完成一次子任务委派');
    final tasks = (context.arguments['tasks'] as List)
        .cast<Map>()
        .map((value) => ReadOnlySubagentTask(
            goal: value['goal'] as String,
            context: value['context'] as String,
            paths: (value['paths'] as List).cast<String>()))
        .toList();
    if (tasks.any((task) =>
        task.paths.any((path) => !path.startsWith('${workspace.fileRoot}/')))) {
      return _failure('subagent_invalid_scope', '子任务只能读取当前工作区的文件');
    }
    final parallel = (await _maxParallel()).clamp(1, _maxTasks).toInt();
    if (!ownsTurn()) return _failure('tool_cancelled', '委派已取消');
    final results = List<ReadOnlySubagentResult>.filled(
        tasks.length, const ReadOnlySubagentResult(status: 'not_started'));
    await _manager.runChildren(
      parent: execution.run,
      maxConcurrentChildren: parallel,
      timeLimit: const Duration(seconds: 40),
      children: [
        for (var index = 0; index < tasks.length; index++)
          (AgentRun child) async {
            try {
              results[index] = await _runChild(context, child, tasks[index]);
            } catch (_) {
              results[index] = const ReadOnlySubagentResult(status: 'failed');
            }
            return AgentRunOutcome.completed;
          },
      ],
    );
    if (!ownsTurn()) return _failure('tool_cancelled', '委派已取消');
    final completed =
        results.where((result) => result.status == 'completed').length;
    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: '子任务完成 $completed/${tasks.length}',
      data: {
        'delegationStarted': true,
        'subagents': results.map((result) => result.toJson()).toList()
      },
    );
  }

  static ToolResult _failure(String code, String summary) => ToolResult(
      toolName: name,
      status: ToolExecutionStatus.failure,
      summary: summary,
      errorMessage: code);
}

const _english =
    'Delegate at most one batch of independent local research tasks '
    'per turn. Each subagent plans separately and may read only explicitly listed '
    'files in the current workspace. Provide all facts needed for the assignment. '
    'Use ordinary parallel file reads when the operation is already known. '
    'Use returned references and findings as evidence. Tasks cannot write, ask the user, or delegate again.';
const _chinese = '每轮可委派一批独立的本地查证任务。子任务单独规划，仅能读取明确列出的当前工作区文件。'
    '提供完成目标所需的已知事实。已确定读取操作时直接并发读取。以回传的实际来源和结论作为证据。'
    '子任务无法写入、向用户提问或继续委派。';
