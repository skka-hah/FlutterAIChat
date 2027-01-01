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

/// Starts independent, scoped read-only subagents and returns their receipts.
class DelegateReadonlyToolHandler extends ToolHandler {
  DelegateReadonlyToolHandler({
    required AgentRunManager manager,
    required Future<int> Function() maxParallel,
    required Future<ReadOnlySubagentResult> Function(
            ToolExecutionContext parent,
            AgentRun child,
            ReadOnlySubagentTask task)
        runChild,
    bool supportsWebResearch = false,
    bool supportsWorkspaceExplore = true,
    Duration? batchTimeLimitOverride,
  })  : _manager = manager,
        _maxParallel = maxParallel,
        _runChild = runChild,
        _supportsWebResearch = supportsWebResearch,
        _supportsWorkspaceExplore = supportsWorkspaceExplore,
        _batchTimeLimitOverride = batchTimeLimitOverride;

  static const name = 'delegate_readonly';
  static const _maxTasksPerBatch = 3;
  static const _maxBatchesPerTurn = 2;
  static const _maxTotalTasksPerTurn = 4;
  static const _maxPaths = 4;

  final AgentRunManager _manager;
  final Future<int> Function() _maxParallel;
  final Future<ReadOnlySubagentResult> Function(
      ToolExecutionContext, AgentRun, ReadOnlySubagentTask) _runChild;
  final bool _supportsWebResearch;
  final bool _supportsWorkspaceExplore;
  final Duration? _batchTimeLimitOverride;

  List<String> get _allowedProfiles => [
        ReadOnlySubagentProfile.workspaceFiles.wireName,
        if (_supportsWorkspaceExplore)
          ReadOnlySubagentProfile.workspaceExplore.wireName,
        if (_supportsWebResearch) ReadOnlySubagentProfile.webResearch.wireName,
      ];

  @override
  ToolDefinition get definition => ToolDefinition(
        name: name,
        title: 'Delegate read-only work',
        localizedTitle: const LocalizedToolText(
            english: 'Delegate read-only work', chinese: '委派只读子任务'),
        supportedPlatforms: [
          'android',
          'ios',
          'macos',
          'windows',
          'linux',
          if (_supportsWebResearch) 'web',
        ],
        descriptionForModel: _descriptionEnglish(),
        localizedDescriptionForModel: LocalizedToolText(
          english: _descriptionEnglish(),
          chinese: _descriptionChinese(),
        ),
        argumentSchema: ToolArgumentSchema(properties: {
          'tasks': ToolArgumentProperty(
            type: 'array',
            description:
                'One to three independent read-only assignments ready to run.',
            minItems: 1,
            maxItems: _maxTasksPerBatch,
            items: ToolArgumentProperty(
              type: 'object',
              description: 'One read-only assignment with everything it needs.',
              required: const ['goal'],
              additionalProperties: false,
              properties: {
                'profile': ToolArgumentProperty.string(
                  enumValues: _allowedProfiles,
                  description:
                      'Capability profile: workspace_files (default when paths are supplied), '
                      'workspace_explore (LS/Glob/Grep/Read in current workspace), '
                      'or web_research (parallel web_search and fetch_webpage).',
                ),
                'goal': const ToolArgumentProperty.string(
                  description: 'Independent objective, up to 400 characters.',
                ),
                'context': const ToolArgumentProperty.string(
                  description: 'Optional relevant facts, up to 1200 characters.',
                ),
                'paths': const ToolArgumentProperty(
                  type: 'array',
                  description:
                      'Exact absolute agent file paths in the current workspace. '
                      'Required for workspace_files, optional hints for workspace_explore, '
                      'and omitted for web_research.',
                  maxItems: _maxPaths,
                  items: ToolArgumentProperty.string(
                    description: 'Existing workspace file path.',
                  ),
                ),
              },
            ),
          ),
        }, required: const [
          'tasks',
        ]),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    const error =
        'Provide 1–3 independent tasks with a bounded goal, optional context, '
        'valid profile (workspace_files, workspace_explore, or web_research), '
        'and up to 4 exact workspace paths when using workspace_files.';
    ToolArgumentResolution invalid([String? detail]) =>
        ToolArgumentResolution.invalid(
          errorCode: 'invalid_subagent_tasks',
          errorSummary: '子任务参数无效',
          errorContextText: detail ?? error,
        );
    final tasks = rawArguments['tasks'];
    if (tasks is! List || tasks.isEmpty || tasks.length > _maxTasksPerBatch) {
      return invalid();
    }
    final normalized = <Map<String, dynamic>>[];
    for (final task in tasks) {
      if (task is! Map) return invalid();
      final goal = task['goal'];
      final context = task['context'] ?? '';
      final rawProfile = task['profile'];
      final rawPaths = task['paths'];
      if (goal is! String ||
          goal.trim().isEmpty ||
          goal.length > 400 ||
          context is! String ||
          context.length > 1200) {
        return invalid();
      }

      ReadOnlySubagentProfile profile;
      if (rawProfile == null) {
        profile = ReadOnlySubagentProfile.workspaceFiles;
      } else {
        final parsed = ReadOnlySubagentProfile.tryParse(rawProfile);
        if (parsed == null) {
          return invalid('Unsupported subagent profile: $rawProfile.');
        }
        profile = parsed;
      }

      if (profile == ReadOnlySubagentProfile.webResearch &&
          !_supportsWebResearch) {
        return invalid('web_research subagents are not enabled in this session.');
      }
      if (profile == ReadOnlySubagentProfile.workspaceExplore &&
          !_supportsWorkspaceExplore) {
        return invalid(
            'workspace_explore subagents are not enabled in this session.');
      }

      final pathsList = <String>[];
      if (profile == ReadOnlySubagentProfile.workspaceFiles) {
        if (rawPaths is! List || rawPaths.length > _maxPaths) {
          return invalid();
        }
        if (!_validWorkspacePaths(rawPaths)) return invalid();
        pathsList.addAll(rawPaths.cast<String>().toSet());
      } else if (profile == ReadOnlySubagentProfile.workspaceExplore) {
        if (rawPaths != null) {
          if (rawPaths is! List ||
              rawPaths.length > _maxPaths ||
              !_validWorkspacePaths(rawPaths)) {
            return invalid();
          }
          pathsList.addAll(rawPaths.cast<String>().toSet());
        }
      } else if (profile == ReadOnlySubagentProfile.webResearch) {
        if (rawPaths != null && (rawPaths is! List || rawPaths.isNotEmpty)) {
          return invalid('web_research tasks must not pass workspace paths.');
        }
      }

      normalized.add({
        'profile': profile.wireName,
        'goal': goal.trim(),
        'context': context.trim(),
        'paths': pathsList,
      });
    }
    return ToolArgumentResolution.valid({'tasks': normalized});
  }

  bool _validWorkspacePaths(List<dynamic> paths) => paths.every((path) =>
      path is String &&
      path.startsWith('/workspaces/') &&
      path.length <= 320 &&
      !path.contains(RegExp(r'[\x00\r\n]')));

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final execution = context.localAgentExecution;
    final workspace = context.workspace;
    bool ownsTurn() =>
        execution != null &&
        identical(_manager.mainTurnForGroup(context.groupId), execution.run) &&
        execution.run.turnId == execution.turnId &&
        !execution.run.isCancellationRequested;
    if (execution == null || !ownsTurn()) {
      return _failure('subagent_unavailable', '当前执行无法启动只读子任务');
    }

    var priorBatches = 0;
    var priorTasks = 0;
    for (final event in context.currentTurnEvents) {
      if (event.eventType != ChatEventType.toolResult &&
          event.eventType != ChatEventType.toolError) {
        continue;
      }
      final payload = event.payloadJson;
      if (payload?['toolName'] != name) continue;
      final data = payload?['data'];
      if (data is! Map || data['delegationStarted'] != true) continue;
      priorBatches += 1;
      final subagents = data['subagents'];
      if (subagents is List) {
        priorTasks += subagents.length;
      } else {
        priorTasks += 1;
      }
    }

    final tasks = (context.arguments['tasks'] as List)
        .cast<Map>()
        .map((value) => ReadOnlySubagentTask(
              profile: ReadOnlySubagentProfile.tryParse(value['profile']) ??
                  ReadOnlySubagentProfile.workspaceFiles,
              goal: value['goal'] as String,
              context: value['context'] as String,
              paths: (value['paths'] as List).cast<String>(),
            ))
        .toList(growable: false);

    if (priorBatches >= _maxBatchesPerTurn ||
        priorTasks + tasks.length > _maxTotalTasksPerTurn) {
      return _failure('subagent_turn_limit', '本轮子任务委派已达上限');
    }

    final needsWorkspace = tasks.any((task) =>
        task.profile == ReadOnlySubagentProfile.workspaceFiles ||
        task.profile == ReadOnlySubagentProfile.workspaceExplore);
    if (needsWorkspace &&
        (workspace == null || context.hostAdapters.fileTools == null)) {
      return _failure('subagent_unavailable', '当前会话缺少工作区文件能力');
    }
    if (needsWorkspace &&
        tasks.any((task) => task.paths.any((path) =>
            path != workspace!.fileRoot &&
            !path.startsWith('${workspace.fileRoot}/')))) {
      return _failure('subagent_invalid_scope', '子任务只能读取当前工作区的文件');
    }

    final parallel = (await _maxParallel()).clamp(1, _maxTasksPerBatch).toInt();
    if (!ownsTurn()) return _failure('tool_cancelled', '委派已取消');

    final results = [
      for (final task in tasks)
        ReadOnlySubagentResult(
          status: 'not_started',
          goal: task.goal,
          profile: task.profile,
        ),
    ];

    final hasWeb =
        tasks.any((task) => task.profile == ReadOnlySubagentProfile.webResearch);
    final hasExplore = tasks.any(
        (task) => task.profile == ReadOnlySubagentProfile.workspaceExplore);
    final batchLimit = _batchTimeLimitOverride ??
        (hasWeb
            ? const Duration(seconds: 65)
            : hasExplore
                ? const Duration(seconds: 50)
                : const Duration(seconds: 40));

    await _manager.runChildren(
      parent: execution.run,
      maxConcurrentChildren: parallel,
      timeLimit: batchLimit,
      children: [
        for (var index = 0; index < tasks.length; index++)
          (AgentRun child) async {
            try {
              results[index] = await _runChild(context, child, tasks[index]);
            } catch (_) {
              results[index] = ReadOnlySubagentResult(
                status: 'failed',
                goal: tasks[index].goal,
                profile: tasks[index].profile,
              );
            }
            return AgentRunOutcome.completed;
          },
      ],
    );
    if (!ownsTurn()) return _failure('tool_cancelled', '委派已取消');

    final completed =
        results.where((result) => result.status == 'completed').length;
    final webSourceCount =
        results.fold<int>(0, (sum, r) => sum + r.webSources.length);
    final fileSourceCount =
        results.fold<int>(0, (sum, r) => sum + r.sources.length);

    return ToolResult(
      toolName: name,
      status: ToolExecutionStatus.success,
      summary: '子任务完成 $completed/${tasks.length}',
      data: {
        'delegationStarted': true,
        'batchIndex': priorBatches + 1,
        'completedCount': completed,
        'totalCount': tasks.length,
        'fileSourceCount': fileSourceCount,
        'webSourceCount': webSourceCount,
        'subagents': results.map((result) => result.toJson()).toList(),
      },
    );
  }

  String _descriptionEnglish() {
    final profiles = <String>[
      'workspace_files (read explicitly listed workspace files)',
      if (_supportsWorkspaceExplore)
        'workspace_explore (discover and read files inside the current workspace with LS/Glob/Grep/Read)',
      if (_supportsWebResearch)
        'web_research (run independent web_search and fetch_webpage research branches in parallel)',
    ].join('; ');
    return 'Delegate up to 3 independent read-only research assignments per batch '
        '(up to 2 batches and 4 total subagents per turn). Supported profiles: $profiles. '
        'Each subagent plans in its own clean context and returns concise findings plus '
        'verified sources it actually read or fetched. Use ordinary parallel tool calls '
        'when exact reads or a single lookup already suffice. Subagents cannot write files, '
        'ask the user, or delegate again.';
  }

  String _descriptionChinese() {
    final profiles = <String>[
      'workspace_files（读取明确列出的当前工作区文件）',
      if (_supportsWorkspaceExplore)
        'workspace_explore（在当前工作区内用 LS/Glob/Grep/Read 自主查证）',
      if (_supportsWebResearch)
        'web_research（并行开展独立的 web_search 与 fetch_webpage 公开网页调研）',
    ].join('；');
    return '每批可委派 1 至 3 个独立的只读查证子任务（每轮最多 2 批、合计 4 个子任务）。'
        '支持能力档位：$profiles。每个子任务在干净上下文中独立规划，返回简明结论及实际读取或抓取的来源证据。'
        '若单次查询或已知路径的并发读取即可完成，请直接调用普通工具。子任务无法写入、向用户提问或继续委派。';
  }

  static ToolResult _failure(String code, String summary) => ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        summary: summary,
        errorMessage: code,
      );
}
