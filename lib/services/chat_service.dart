import '../models/chat_event.dart';
import '../models/llm/base_llm.dart';
import '../models/llm/llm_config.dart';
import '../models/tool/tool_invocation.dart';
import 'memory/memory_session.dart';
import 'prompt/prompt_locale.dart';
import 'tool_call_service.dart';
import 'agent_run_manager.dart';
import '../utils/logger.dart';

class ChatConfig {
  String systemPrompt = "";
  String userSystemPrompt = "";
  PromptLocale promptLocale = PromptLocale.english;
  final LLMConfig? runtimeConfigOverride;
  final LLMConfig? sideRuntimeConfigOverride;

  /// An explicit auxiliary binding could not be resolved. Skip these requests
  /// instead of routing conversation data to the primary or global model.
  final bool sideModelUnavailable;

  /// Optional side-model memory scope owned by this execution.
  final MemorySession? memory;

  /// Receives planner preview events for this request.
  final PlannerRuntimeStreamListener? onPlannerRuntimeStream;

  /// Clears a superseded in-flight preview before a steer is accepted.
  final Future<void> Function()? onPlannerInterrupted;

  /// Active execution that owns this planner request.
  final AgentRun? run;

  /// Reports retry progress to the execution that owns the request.
  final void Function(LlmRetryProgress progress)? onPlannerRetryScheduled;

  ChatConfig({
    required this.systemPrompt,
    this.userSystemPrompt = '',
    this.promptLocale = PromptLocale.english,
    this.runtimeConfigOverride,
    this.sideRuntimeConfigOverride,
    this.sideModelUnavailable = false,
    this.memory,
    this.onPlannerRuntimeStream,
    this.onPlannerInterrupted,
    this.run,
    this.onPlannerRetryScheduled,
  });
}

class ChatService {
  static const String _tag = 'ChatService';
  final BaseLLM _llm;
  final ToolCallService? _toolCallService;

  ChatService({
    required BaseLLM llm,
    ToolCallService? toolCallService,
  })  : _llm = llm,
        _toolCallService = toolCallService;

  // 暴露LLM实例供外部使用
  BaseLLM get llm => _llm;

  /// Returns the runtime model name that budget services should evaluate.
  String getModelName(ChatConfig config) {
    return _llm.getModelName(config);
  }

  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final toolCallService = _toolCallService;
    if (toolCallService == null) {
      return const ToolPreparationResult.noTool();
    }

    try {
      return await toolCallService.executeToolInvocation(
        groupId: groupId,
        invocation: invocation,
        trustTool: trustTool,
        turnId: turnId,
        currentTurnEvents: currentTurnEvents,
        sideRuntimeConfigOverride: sideRuntimeConfigOverride,
        onExecutionStarted: onExecutionStarted,
      );
    } catch (e, stackTrace) {
      Logger.e(_tag, '工具执行失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      return const ToolPreparationResult.noTool();
    }
  }
}
