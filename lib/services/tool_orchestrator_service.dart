import 'dart:async';

import '../models/chat_event.dart';
import '../models/chat_message.dart';
import '../models/llm/llm_config.dart';
import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_definition.dart';
import '../models/tool/tool_policy.dart';
import '../models/tool/tool_invocation.dart';
import '../models/tool/tool_result.dart';
import '../models/trace/chat_trace_event.dart';
import '../tools/adapters/tool_host_adapters.dart';
import '../tools/core/tool_argument_log.dart';
import '../tools/core/tool_argument_resolution.dart';
import '../tools/core/tool_execution_context.dart';
import '../tools/core/tool_runtime_registry.dart';
import '../utils/logger.dart';
import 'chat_trace_recorder.dart';
import 'tool_call_service.dart';
import 'tool_policy_service.dart';

/// Executes already-decided tool invocations and packages runtime context back
/// to the caller.
class ToolOrchestratorService {
  static const _tag = 'ToolOrchestratorService';
  ToolOrchestratorService({
    ToolRuntimeRegistry? runtimeRegistry,
    ToolPolicyService? toolPolicyService,
    ChatTraceRecorder? traceRecorder,
    ToolHostAdapters hostAdapters = const ToolHostAdapters(),
  })  : _runtimeRegistry = runtimeRegistry,
        _toolPolicyService = toolPolicyService,
        _traceRecorder = traceRecorder,
        _hostAdapters = hostAdapters;

  final ToolRuntimeRegistry? _runtimeRegistry;
  final ToolPolicyService? _toolPolicyService;
  final ChatTraceRecorder? _traceRecorder;
  final ToolHostAdapters _hostAdapters;

  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    bool explicitlyConfirmed = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final cancellation = isCancellationRequested ??
        (localAgentExecution == null
            ? null
            : () => localAgentExecution.run.isCancellationRequested);
    final stopped = ToolPreparationResult(
      toolResult:
          ToolResult.notExecutedAfterStop(toolName: invocation.toolName),
    );
    if (cancellation?.call() == true) return stopped;
    Logger.i(
      _tag,
      'executeToolInvocation start groupId=$groupId tool=${invocation.toolName} trustTool=$trustTool rawArgs=${toolArgumentsForLog(invocation.toolName, invocation.arguments)}',
    );
    final runtimeHandler = _runtimeRegistry?.findHandler(invocation.toolName);
    if (runtimeHandler == null) {
      Logger.w(
        _tag,
        'no runtime handler found for tool=${invocation.toolName}',
      );
      return const ToolPreparationResult.noTool();
    }
    final toolDefinition = runtimeHandler.definition;
    final bindApproval = toolDefinition.bindsApprovalTarget;
    if (trustTool && !bindApproval) {
      await _toolPolicyService?.trustTool(invocation.toolName);
    }
    if (toolDefinition.resolvedRuntimeKind == ToolRuntimeKind.userInteraction) {
      throw UnsupportedError(
        'user interaction tools must suspend the turn before runtime execution',
      );
    }
    final alreadyConfirmed =
        invocation.status == ToolInvocationStatus.awaitingConfirmation &&
            (!bindApproval || explicitlyConfirmed);
    final toolAccess =
        await _resolveToolAccess(toolDefinition, currentTurnEvents);
    if (cancellation?.call() == true) return stopped;
    if (!bindApproval &&
        !alreadyConfirmed &&
        toolAccess.executionDecision ==
            ToolPolicyDecision.requireConfirmation) {
      return _pendingConfirmation(invocation, toolAccess);
    }
    if (toolAccess.executionDecision == ToolPolicyDecision.blocked) {
      Logger.w(
        _tag,
        'tool execution blocked by policy tool=${invocation.toolName}',
      );
      final failureResult = _attachToolAccess(
        ToolResult(
          toolName: invocation.toolName,
          status: ToolExecutionStatus.failure,
          summary: '工具执行被策略阻止',
          errorMessage: 'tool_blocked',
          data: {
            'reason': 'tool_blocked',
          },
        ),
        toolAccess,
      );
      return ToolPreparationResult(
        toolInvocation: invocation.copyWith(
          status: ToolInvocationStatus.cancelled,
          summary: '工具执行已阻止：${toolDefinition.title}',
          requiresConfirmation: false,
        ),
        toolAccess: toolAccess,
        toolResult: failureResult,
        executionStarted: false,
      );
    }
    if (toolDefinition.requiresBoundApproval &&
        invocation.status == ToolInvocationStatus.awaitingConfirmation &&
        !alreadyConfirmed) {
      return _pendingConfirmation(invocation, toolAccess);
    }
    // The persisted approval already contains the normalized, bound target.
    final normalizedArguments = bindApproval && alreadyConfirmed
        ? ToolArgumentResolution.valid(invocation.arguments)
        : await runtimeHandler.normalizeArguments(
            rawArguments: invocation.arguments,
            userMessage: invocation.summary,
            history: const <ChatMessage>[],
            now: DateTime.now(),
          );
    if (cancellation?.call() == true) return stopped;
    if (!normalizedArguments.isValid) {
      final failureResult = _attachToolAccess(
        ToolResult(
          toolName: invocation.toolName,
          status: ToolExecutionStatus.failure,
          summary: normalizedArguments.errorSummary ?? '工具执行失败：参数无效',
          errorMessage: normalizedArguments.errorCode ?? 'invalid_arguments',
          data: {
            'reason': normalizedArguments.errorCode ?? 'invalid_arguments',
            if (const {
                  'create_application',
                  'create_application__guideline',
                  'create_visualization',
                  'create_visualization__guideline',
                  'inspect_application',
                }.contains(invocation.toolName) &&
                normalizedArguments.errorContextText != null)
              'message': normalizedArguments.errorContextText,
          },
        ),
        toolAccess,
      );
      Logger.w(
        _tag,
        'tool argument validation failed tool=${invocation.toolName} error=${normalizedArguments.errorCode ?? 'invalid_arguments'} rawArgs=${toolArgumentsForLog(invocation.toolName, invocation.arguments)}',
      );
      _recordTrace(
        turnId: turnId,
        stage: ChatTraceStage.toolExecuteDone,
        status: ChatTraceStatus.failure,
        summary: '工具参数校验失败',
        data: {
          'toolName': invocation.toolName,
          'resultStatus': failureResult.status.name,
          'errorCode': failureResult.errorMessage,
        },
      );
      return ToolPreparationResult(
        toolInvocation: invocation.copyWith(
          status: ToolInvocationStatus.cancelled,
          summary: normalizedArguments.errorSummary ?? '工具执行失败：参数无效',
          requiresConfirmation: false,
        ),
        toolAccess: toolAccess,
        toolResult: failureResult,
        executionStarted: false,
      );
    }
    final resolvedWorkspace =
        await _hostAdapters.workspace?.resolveWorkspaceForGroup(groupId);
    if (cancellation?.call() == true) return stopped;
    final executionContext = ToolExecutionContext(
      groupId: groupId,
      toolName: invocation.toolName,
      arguments: normalizedArguments.normalizedArguments,
      history: const <ChatMessage>[],
      currentTurnEvents: currentTurnEvents,
      now: DateTime.now(),
      hostAdapters: _hostAdapters,
      cwd: resolvedWorkspace?.fileRoot ?? '/',
      workspace: resolvedWorkspace,
      sideRuntimeConfigOverride: sideRuntimeConfigOverride,
      sideModelUnavailable: sideModelUnavailable,
      localAgentExecution: localAgentExecution,
      isCancellationRequested: cancellation,
      explicitlyConfirmed: explicitlyConfirmed && alreadyConfirmed,
      toolAccess: toolAccess,
      callId: localAgentExecution != null && invocation.stepId != null
          ? '${localAgentExecution.turnId}:${invocation.stepId}'
          : null,
    );
    final requestApproval = bindApproval &&
        !alreadyConfirmed &&
        toolAccess.executionDecision == ToolPolicyDecision.requireConfirmation;
    final grantPermission = bindApproval &&
        !toolDefinition.requiresExplicitApproval &&
        alreadyConfirmed &&
        trustTool;
    if (requestApproval || grantPermission) {
      final target = runtimeHandler.bindApprovalTarget(executionContext);
      if (!target.isValid) {
        return ToolPreparationResult(
          toolResult: _attachToolAccess(
            ToolResult(
              toolName: invocation.toolName,
              status: ToolExecutionStatus.failure,
              summary: target.errorSummary ?? '无法确定授权目标',
              errorMessage: target.errorCode ?? 'invalid_approval_target',
            ),
            toolAccess,
          ),
          toolAccess: toolAccess,
        );
      }
      if (requestApproval) {
        return _pendingConfirmation(
          invocation.copyWith(arguments: target.normalizedArguments),
          toolAccess,
        );
      }
      await _toolPolicyService?.trustTool(invocation.toolName);
      if (cancellation?.call() == true) return stopped;
    }

    final runningInvocation = invocation.copyWith(
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：${toolDefinition.title}',
      requiresConfirmation: false,
    );
    Logger.i(
      _tag,
      'tool normalized arguments tool=${invocation.toolName} args=${toolArgumentsForLog(invocation.toolName, normalizedArguments.normalizedArguments)}',
    );
    if (onExecutionStarted != null) {
      await onExecutionStarted(
        invocation: runningInvocation,
        toolAccess: toolAccess,
      );
    }
    if (cancellation?.call() == true) return stopped;
    final toolResult = _attachToolAccess(
      await runtimeHandler.execute(executionContext),
      toolAccess,
    );
    if (toolResult.isSkipped) {
      Logger.i(_tag, 'tool execution skipped tool=${invocation.toolName}');
    } else {
      Logger.i(
        _tag,
        'tool execution finished tool=${invocation.toolName} status=${toolResult.status.name} summary=${toolResult.summary}',
      );
      _recordTrace(
        turnId: turnId,
        stage: ChatTraceStage.toolExecuteDone,
        status: toolResult.status == ToolExecutionStatus.success
            ? ChatTraceStatus.success
            : ChatTraceStatus.failure,
        summary: '工具执行完成',
        data: {
          'toolName': invocation.toolName,
          'resultStatus': toolResult.status.name,
        },
      );
    }
    return ToolPreparationResult(
      toolInvocation: runningInvocation,
      toolAccess: toolAccess,
      toolResult: toolResult,
      executionStarted: onExecutionStarted != null,
    );
  }

  ToolPreparationResult _pendingConfirmation(
      ToolInvocation invocation, ToolAccessSnapshot access) {
    Logger.i(
      _tag,
      'tool requires confirmation before execution tool=${invocation.toolName}',
    );
    return ToolPreparationResult(
      toolInvocation: invocation.copyWith(
        status: ToolInvocationStatus.awaitingConfirmation,
        summary: '请确认执行工具：${access.definition.title}',
        requiresConfirmation: true,
      ),
      toolAccess: access,
      toolResult: null,
    );
  }

  void _recordTrace({
    required String? turnId,
    required ChatTraceStage stage,
    required ChatTraceStatus status,
    required String summary,
    required Map<String, dynamic> data,
  }) {
    final traceRecorder = _traceRecorder;
    if (traceRecorder == null || turnId == null) {
      return;
    }
    traceRecorder.record(
      turnId: turnId,
      stage: stage,
      status: status,
      summary: summary,
      data: data,
    );
  }

  Future<ToolAccessSnapshot> _resolveToolAccess(
    ToolDefinition tool,
    List<ChatEvent> currentTurnEvents,
  ) async {
    final toolPolicyService = _toolPolicyService;
    if (toolPolicyService == null) {
      throw StateError(
        'toolPolicyService is required when runtime resolves tool access',
      );
    }
    return toolPolicyService.resolveToolAccess(tool,
        currentTurnEvents: currentTurnEvents);
  }

  ToolResult _attachToolAccess(
    ToolResult result,
    ToolAccessSnapshot toolAccess,
  ) {
    return ToolResult(
      toolName: result.toolName,
      status: result.status,
      summary: result.summary,
      data: result.data,
      errorMessage: result.errorMessage,
      executionPolicy: toolAccess.executionPolicyLabel,
      toolAccess: toolAccess.toJson(),
    );
  }
}
