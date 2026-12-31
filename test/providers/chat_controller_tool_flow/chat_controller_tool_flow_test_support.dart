import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../support/pending_interaction_fixture.dart';
import '../../testing/testing.dart';

int _testDatabaseCounter = 0;

void initToolFlowTestDatabase() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
}

DatabaseHelper createToolFlowTestDatabaseHelper() {
  _testDatabaseCounter += 1;
  return DatabaseHelper(
    databaseName:
        'chat_controller_tool_flow_test_${DateTime.now().microsecondsSinceEpoch}_$_testDatabaseCounter.db',
  );
}

ProviderContainer createToolFlowContainer({
  required DatabaseHelper databaseHelper,
  required ChatService chatService,
  ChatTraceRecorder? traceRecorder,
  ChatSendCoordinator? coordinator,
  TurnHarness? harness,
  ChatSessionCoordinator? sessionCoordinator,
  ChatSummaryController? summaryController,
  ChatPreferencesController? preferencesController,
}) {
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => databaseHelper),
      chatServiceProvider.overrideWith((ref) => chatService),
      skillRuntimeServiceProvider.overrideWith(
        (ref) => EmptySkillRuntimeService(),
      ),
      if (coordinator != null)
        chatSendCoordinatorProvider.overrideWith((ref) => coordinator),
      if (harness != null)
        turnHarnessFactoryProvider.overrideWith((ref) => (_) => harness),
      if (sessionCoordinator != null)
        chatSessionCoordinatorProvider
            .overrideWith((ref) => sessionCoordinator),
      if (summaryController != null)
        chatSummaryControllerProvider.overrideWith((ref) => summaryController),
      if (preferencesController != null)
        chatPreferencesControllerProvider
            .overrideWith((ref) => preferencesController),
      if (traceRecorder != null)
        traceRecorderProvider.overrideWith((ref) => traceRecorder),
      scrollControllerProvider.overrideWith((ref) => ScrollController()),
      textControllerProvider.overrideWith((ref) => TextEditingController()),
      focusNodeProvider.overrideWith((ref) => FocusNode()),
    ],
  );
}

Future<void> waitForSendPhase(
  ProviderContainer container,
  ChatSendPhase phase,
) async {
  if (container.read(sendPhaseProvider) == phase) {
    await pumpEventQueue();
    return;
  }
  final completer = Completer<void>();
  late final ProviderSubscription<ChatSendPhase> subscription;
  subscription = container.listen<ChatSendPhase>(
    sendPhaseProvider,
    (_, next) {
      if (!completer.isCompleted && next == phase) {
        completer.complete();
      }
    },
  );
  try {
    await completer.future.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
  } finally {
    subscription.close();
  }
}

Future<({int groupId, ChatMessage confirmationMessage})>
    seedPendingConfirmationCard({
  required DatabaseHelper databaseHelper,
  required ProviderContainer container,
  required int turnId,
  required String text,
  required Map<String, dynamic> payloadJson,
}) async {
  final groupId = await databaseHelper.insertGroup(ChatGroup(title: 'group'));
  container.read(currentGroupProvider.notifier).state =
      ChatGroup(id: groupId, title: 'group');
  await databaseHelper.insertTurn(ChatTurn(
    id: turnId,
    groupId: groupId,
    status: ChatTurnStatus.awaitingToolConfirmation,
    userInput: 'fixture',
  ));
  final confirmationMessage = ChatMessage(
    text: text,
    role: MessageRole.assistant,
    status: MessageStatus.completed,
    contentType: MessageContentType.actionConfirmation,
    payloadJson: payloadJson,
  );
  confirmationMessage.id =
      await insertPendingCard(databaseHelper, confirmationMessage, groupId);
  container
      .read(selectedMessagesNotifierProvider)
      .setMessages([confirmationMessage]);
  return (groupId: groupId, confirmationMessage: confirmationMessage);
}

class EmptySkillRuntimeService extends SkillRuntimeService {
  EmptySkillRuntimeService()
      : super(
          storageService: SkillStorageService(
            rootDirectoryProvider: () async =>
                throw UnimplementedError('not used in this test'),
          ),
        );

  @override
  Future<List<SkillDescriptor>> listAvailableSkills() async => const [];

  @override
  Future<List<SkillCatalogEntry>> listSkillCatalogEntries() async => const [];
}

class FakeChatService extends ChatService {
  final ToolPreparationResult? confirmedToolResult;
  final List<bool> confirmedTrustFlags = [];
  final List<String?> confirmedTurnIds = [];

  FakeChatService({
    this.confirmedToolResult,
  }) : super(llm: FakeBaseLLM(modelName: 'noop'));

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
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    confirmedTrustFlags.add(trustTool);
    confirmedTurnIds.add(turnId);
    return confirmedToolResult ?? const ToolPreparationResult.noTool();
  }
}

class FakeTurnHarness extends TurnHarness {
  final DatabaseHelper databaseHelper;
  final List<ChatEvent> events;
  final List<ChatEvent> resumedEvents;
  final List<ChatEvent> resumedQuestionEvents;
  final List<ChatTurn> recordedTurns = [];
  final List<int> resumedTurnIds = [];
  final List<int> resumedQuestionTurnIds = [];
  final List<bool> resumedTrustFlags = [];
  // The test controls both sides of the preparation boundary, even on a
  // slow runner. Await the send before disposing its provider container.
  final firstRunStarted = Completer<void>();
  final resumeQuestionStarted = Completer<void>();
  final resumeBeforeGateReached = Completer<void>();
  final Completer<void>? runTurnGate;
  final Completer<void>? resumeQuestionGate;
  final Completer<void>? resumeEventGate;
  final int? resumeEventGateIndex;
  final Object? runTurnError;
  final String? runTurnFailureCode;

  FakeTurnHarness({
    required this.databaseHelper,
    required this.events,
    this.resumedEvents = const [],
    this.resumedQuestionEvents = const [],
    this.runTurnGate,
    this.resumeQuestionGate,
    this.resumeEventGate,
    this.resumeEventGateIndex,
    this.runTurnError,
    this.runTurnFailureCode,
  }) : super(
          plannerService: AgentPlannerService(
            llm: FakeBaseLLM(modelName: 'noop'),
          ),
          turnRepository: ChatTurnRepository(databaseHelper),
          eventRepository: ChatEventRepository(databaseHelper),
          transcriptBuilderService: TranscriptBuilderService(
            eventRepository: ChatEventRepository(databaseHelper),
          ),
          turnVerifier: TurnVerifier(),
          toolCallService: ToolCallService(
            toolExecutor: ToolExecutor(chatStorage: databaseHelper),
          ),
          chatStorage: databaseHelper,
        );

  @override
  Stream<ChatEvent> runTurn({
    required ChatTurn turn,
    required ChatConfig config,
  }) async* {
    recordedTurns.add(turn);
    if (!firstRunStarted.isCompleted) firstRunStarted.complete();
    final gate = runTurnGate;
    if (gate != null) {
      await gate.future;
    }
    final error = runTurnError;
    if (error != null) {
      throw error;
    }
    for (final event in events) {
      if (event.eventType == ChatEventType.assistantToolConfirmation) {
        await ChatTurnRepository(databaseHelper)
            .markAwaitingToolConfirmation(turn.id!);
        yield await recordPendingRequest(
          databaseHelper,
          ChatMessage(
            text: event.content!,
            role: MessageRole.assistant,
            contentType: MessageContentType.actionConfirmation,
            payloadJson: {...?event.payloadJson, 'agentTurnId': turn.id},
          ),
          turn.groupId,
        );
        continue;
      }
      yield ChatEvent(
        turnId: turn.id ?? event.turnId,
        groupId: turn.groupId,
        sequence: event.sequence,
        eventType: event.eventType,
        role: event.role,
        status: event.status,
        content: event.content,
        payloadJson: event.payloadJson,
        createdAt: event.createdAt,
      );
    }
    final failureCode = runTurnFailureCode;
    if (failureCode != null && turn.id != null) {
      await ChatTurnRepository(databaseHelper).markFailed(
        turn.id!,
        errorMessage: failureCode,
      );
    }
  }

  @override
  Stream<ChatEvent> resumeAfterConfirmation({
    required int turnId,
    required ToolInvocation invocation,
    required ChatConfig config,
    bool trustTool = false,
  }) async* {
    resumedTurnIds.add(turnId);
    resumedTrustFlags.add(trustTool);
    final repository = ChatTurnRepository(databaseHelper);
    await repository.markRunning(turnId);
    for (var index = 0; index < resumedEvents.length; index += 1) {
      if (resumeEventGate != null && resumeEventGateIndex == index) {
        if (!resumeBeforeGateReached.isCompleted) {
          resumeBeforeGateReached.complete();
        }
        await resumeEventGate!.future;
      }
      final event = resumedEvents[index];
      if (event.eventType == ChatEventType.assistantToolConfirmation) {
        await repository.markAwaitingToolConfirmation(turnId);
      }
      yield ChatEvent(
        turnId: turnId,
        groupId: event.groupId,
        sequence: event.sequence,
        eventType: event.eventType,
        role: event.role,
        status: event.status,
        content: event.content,
        payloadJson: event.payloadJson,
        createdAt: event.createdAt,
      );
    }
  }

  @override
  Stream<ChatEvent> resumeAfterQuestionAnswered({
    required int turnId,
    required AskUserQuestionRequest request,
    required AskUserQuestionResponse response,
    required ChatConfig config,
  }) async* {
    resumedQuestionTurnIds.add(turnId);
    await ChatTurnRepository(databaseHelper).markRunning(turnId);
    if (!resumeQuestionStarted.isCompleted) {
      resumeQuestionStarted.complete();
    }
    final gate = resumeQuestionGate;
    if (gate != null) {
      await gate.future;
    }
    for (final event in resumedQuestionEvents) {
      yield ChatEvent(
        turnId: turnId,
        groupId: event.groupId,
        sequence: event.sequence,
        eventType: event.eventType,
        role: event.role,
        status: event.status,
        content: event.content,
        payloadJson: event.payloadJson,
        createdAt: event.createdAt,
      );
    }
  }
}

class FakeChatSendCoordinator implements ChatSendCoordinator {
  final List<String> sentMessages = [];
  final List<ChatMessage> confirmedMessages = [];
  final List<bool> confirmedTrustFlags = [];
  final List<ChatMessage> cancelledMessages = [];
  final List<ChatMessage> submittedQuestionMessages = [];

  @override
  Future<void> sendMessage(
    String text, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  }) async {
    sentMessages.add(text);
  }

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  }) async {
    sentMessages.add(request.text);
  }

  @override
  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  }) async {
    confirmedMessages.add(message);
    confirmedTrustFlags.add(trustTool);
  }

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {
    cancelledMessages.add(message);
  }

  @override
  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  }) async {
    submittedQuestionMessages.add(message);
  }
}

class FakeChatSessionCoordinator implements ChatSessionCoordinator {
  int loadGroupsCalls = 0;
  int loadCurrentGroupCalls = 0;
  int createNewGroupCalls = 0;
  int loadMessagesCalls = 0;
  int loadMoreMessagesCalls = 0;
  final List<ChatGroup> selectedGroups = [];
  final List<int> deletedGroupIds = [];
  final List<String?> updatedWorkspaceIds = [];

  @override
  Future<void> createNewGroup() async {
    createNewGroupCalls += 1;
  }

  @override
  Future<void> loadCurrentGroup() async {
    loadCurrentGroupCalls += 1;
  }

  @override
  Future<void> loadGroups() async {
    loadGroupsCalls += 1;
  }

  @override
  Future<void> loadMessages() async {
    loadMessagesCalls += 1;
  }

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {
    loadMoreMessagesCalls += 1;
  }

  @override
  Future<void> selectGroup(ChatGroup group) async {
    selectedGroups.add(group);
  }

  @override
  Future<void> deleteGroup(int id) async {
    deletedGroupIds.add(id);
  }

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {
    updatedWorkspaceIds.add(workspaceId);
  }
}

class FakeChatSummaryController implements ChatSummaryController {
  int summarizeCalls = 0;
  int cancelTimerCalls = 0;

  @override
  void cancelAutoSummaryTimer({int? groupId}) {
    cancelTimerCalls += 1;
  }

  @override
  void scheduleAutoSummary({int? groupId}) {}

  @override
  Future<String?> summarizeAndUpdateTitle() async {
    summarizeCalls += 1;
    return 'fake-summary';
  }
}

class FakeChatPreferencesController implements ChatPreferencesController {
  final List<String?> systemPrompts = [];

  @override
  Future<void> setSystemPrompt(String? prompt) async {
    systemPrompts.add(prompt);
  }
}
