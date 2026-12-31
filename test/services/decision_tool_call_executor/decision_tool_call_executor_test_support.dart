import 'dart:async';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';

import '../../testing/testing.dart';

export '../../testing/testing.dart'
    show FakeChatEventRepository, FakeChatStorage, FakeChatTurnRepository;

const askQuestionToolCall = ModelToolCall(
  providerCallId: 'ask',
  toolName: 'ask_user_question',
  arguments: {
    'questions': [
      {'id': 'format', 'question': '请选择格式'},
    ],
  },
  sequence: 0,
);

ChatTurnStepRepository createInMemoryTurnStepRepository() {
  return ChatTurnStepRepository(FakeChatStorage());
}

List<ModelToolCall> readCalls(List<String> filePaths) {
  return [
    for (var index = 0; index < filePaths.length; index += 1)
      ModelToolCall(
        toolName: 'Read',
        arguments: {'file_path': filePaths[index]},
        sequence: index + 1,
      ),
  ];
}

Future<ToolPreparationResult> delayedSuccess(
  String toolName,
  String key, {
  Duration delay = const Duration(milliseconds: 25),
}) async {
  await Future<void>.delayed(delay);
  return ToolPreparationResult(
    toolInvocation: ToolInvocation(
      toolName: toolName,
      arguments: {'file_path': key},
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：$toolName',
      requiresConfirmation: false,
    ),
    toolResult: ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: '$key ok',
      data: {'filePath': key},
    ),
  );
}

Future<ToolPreparationResult> delayedFailure(
  String toolName,
  String key, {
  Duration delay = const Duration(milliseconds: 25),
}) async {
  await Future<void>.delayed(delay);
  return ToolPreparationResult(
    toolInvocation: ToolInvocation(
      toolName: toolName,
      arguments: {'file_path': key},
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：$toolName',
      requiresConfirmation: false,
    ),
    toolResult: ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: '$key failed',
      errorMessage: 'failed_$key',
      data: {'filePath': key},
    ),
  );
}

class RecordingExecutionHandler extends ToolHandler {
  final contexts = <ToolExecutionContext>[];

  @override
  ToolDefinition get definition =>
      const ToolDefinition(name: 'observe_execution');

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    contexts.add(context);
    return const ToolResult(
      toolName: 'observe_execution',
      status: ToolExecutionStatus.success,
      summary: 'Observed execution',
    );
  }
}

class TrackingToolCallService extends ToolCallService {
  final bool announceStart;
  final Map<String, ToolDefinition> definitionsByName;
  final Map<String, Future<ToolPreparationResult> Function()> handlersByKey;
  final Map<String, Completer<ToolPreparationResult>> _pendingCompleters = {};
  final List<String> startedKeys = [];
  final List<String> executedKeys = [];
  final contexts = <String, List<ChatEvent>>{};
  int activeInvocations = 0;
  int maxActiveInvocations = 0;

  TrackingToolCallService({
    this.announceStart = true,
    required this.definitionsByName,
    Map<String, Future<ToolPreparationResult> Function()>? handlersByKey,
  })  : handlersByKey = handlersByKey ?? {},
        super(
          toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        );

  @override
  ToolDefinition? findDefinition(String toolName) {
    return definitionsByName[toolName] ?? super.findDefinition(toolName);
  }

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final key =
        (invocation.arguments['file_path'] ?? invocation.arguments['url'])
            .toString();
    startedKeys.add(key);
    executedKeys.add(key);
    contexts[key] = currentTurnEvents;
    activeInvocations += 1;
    if (activeInvocations > maxActiveInvocations) {
      maxActiveInvocations = activeInvocations;
    }
    try {
      final handler = handlersByKey[key];
      if (handler == null) {
        throw StateError('Missing test handler for $key');
      }
      if (announceStart && onExecutionStarted != null) {
        await onExecutionStarted(
          invocation: invocation,
          toolAccess: ToolAccessSnapshot(
            definition: definitionsByName[invocation.toolName] ??
                ToolDefinition(
                  name: invocation.toolName,
                  title: invocation.toolName,
                ),
            executionDecision: ToolPolicyDecision.autoRun,
            executionPolicyLabel: 'auto_run',
            isVisibleToPlanner: true,
          ),
        );
      }
      final result = await handler();
      return ToolPreparationResult(
        toolInvocation: result.toolInvocation,
        toolAccess: result.toolAccess,
        toolResult: result.toolResult,
        executionStarted: announceStart && onExecutionStarted != null,
      );
    } finally {
      activeInvocations -= 1;
    }
  }

  Future<ToolPreparationResult> pending(String key) {
    final completer = Completer<ToolPreparationResult>();
    _pendingCompleters[key] = completer;
    return completer.future;
  }

  void completePending(String key) {
    final completer = _pendingCompleters.remove(key);
    if (completer == null || completer.isCompleted) {
      return;
    }
    completer.complete(
      ToolPreparationResult(
        toolInvocation: ToolInvocation(
          toolName: key.startsWith('write') ? 'Write' : 'Read',
          arguments: {'file_path': key},
          status: ToolInvocationStatus.running,
          summary: '正在执行工具：$key',
          requiresConfirmation: false,
        ),
        toolResult: ToolResult(
          toolName: key.startsWith('write') ? 'Write' : 'Read',
          status: ToolExecutionStatus.success,
          summary: '$key done',
          data: {'filePath': key},
        ),
      ),
    );
  }
}

/// Thin subclass of [FakeChatEventRepository] that records event-read counts
/// and invokes an optional [onRead] hook for cancellation/steering race tests.
class TrackingChatEventRepository extends FakeChatEventRepository {
  int reads = 0;
  void Function()? onRead;

  List<ChatEvent> get events => recordedEvents;

  @override
  Future<List<ChatEvent>> listEventsByTurn(int turnId) async {
    reads++;
    onRead?.call();
    return super.listEventsByTurn(turnId);
  }
}
