import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../testing/testing.dart';

final int _runToken = DateTime.now().microsecondsSinceEpoch;
int _testDatabaseCounter = 0;

void initSendCoordinatorTestDatabase() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
}

DatabaseHelper createTestDatabaseHelper(String suitePrefix) {
  _testDatabaseCounter += 1;
  return DatabaseHelper(
    databaseName: '${suitePrefix}_${_runToken}_$_testDatabaseCounter.db',
  );
}

FakeBaseLLM createNoopBaseLlm() => FakeBaseLLM(modelName: 'noop');

FakeBaseLLM createImageUnsupportedBaseLlm() => FakeBaseLLM(
      modelName: 'noop',
      config: const {'supportsImageInput': false},
    );

class SubmissionFocusNode extends FocusNode {
  int dismissals = 0;

  @override
  void unfocus({UnfocusDisposition disposition = UnfocusDisposition.scope}) {
    dismissals++;
    super.unfocus(disposition: disposition);
  }
}

Future<ProviderContainer> createSendCoordinatorContainer({
  required DatabaseHelper databaseHelper,
  required TurnHarness harness,
  FocusNode? focusNode,
  ValueChanged<int>? onCreateHarness,
  SkillRuntimeService? skillRuntimeService,
  BaseLLM? llm,
  AppSettingsRepository? settingsRepository,
  ChatTurnRepository? turnRepository,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final resolvedSettingsRepository = settingsRepository ??
      AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
  final resolvedLlm = llm ?? createNoopBaseLlm();
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => databaseHelper),
      if (turnRepository != null)
        chatTurnRepositoryProvider.overrideWith((ref) => turnRepository),
      sharedPreferencesProvider.overrideWith((ref) => preferences),
      appSettingsRepositoryProvider
          .overrideWith((ref) => resolvedSettingsRepository),
      chatServiceProvider.overrideWith((ref) => ChatService(llm: resolvedLlm)),
      turnHarnessFactoryProvider.overrideWith((ref) => (id) {
            onCreateHarness?.call(id);
            return harness;
          }),
      if (skillRuntimeService != null)
        skillRuntimeServiceProvider.overrideWith((ref) => skillRuntimeService),
      if (skillRuntimeService == null)
        skillRuntimeServiceProvider.overrideWith(
          (ref) => CatalogSkillRuntimeService(
            availableCatalog: const [],
            skillByLookup: const {},
          ),
        ),
      scrollControllerProvider.overrideWith((ref) => ScrollController()),
      textControllerProvider.overrideWith((ref) => TextEditingController()),
      focusNodeProvider.overrideWith((ref) => focusNode ?? FocusNode()),
    ],
  );
}

Future<AppSettingsRepository> createSendCoordinatorSettingsRepository({
  required String defaultProviderId,
  required String defaultModelId,
  required List<LlmProviderConfig> providers,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => LlmLocalDefaults(
      defaultProviderId: defaultProviderId,
      defaultModelId: defaultModelId,
      providers: providers,
    ),
  );
}

const boundTestProvider = LlmProviderConfig(
  id: 'bound',
  name: 'Bound',
  apiKey: 'key-secret',
  baseUrl: 'https://bound.example/v1/responses',
  apiStyle: ApiStyle.responses,
  models: [
    LlmProviderModel(id: 'original', name: 'Original'),
    LlmProviderModel(id: 'replacement', name: 'Replacement'),
  ],
);

SessionRuntimeConfig boundTestRuntime(int id) => SessionRuntimeConfig(
      groupId: id,
      providerId: boundTestProvider.id,
      modelId: 'original',
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      reasoningEffort: 'high',
    );

Future<void> waitForSendPhase(
  ProviderContainer container,
  ChatSendPhase phase,
) async {
  // Observe the actual transition. Slow database writes can outlast a fixed
  // polling window, and a fast transition can disappear between polls.
  final reached = Completer<void>();
  final subscription = container.listen(sendPhaseProvider, (_, next) {
    if (next == phase && !reached.isCompleted) reached.complete();
  }, fireImmediately: true);
  try {
    await reached.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('Timed out waiting for send phase $phase'),
    );
  } finally {
    subscription.close();
  }
}

/// Waits deterministically for the throttled runtime preview notifier to commit
/// [text] on [messageId] without relying on fixed wall-clock sleeps.
Future<void> waitForPreviewText(
  ProviderContainer container, {
  required String messageId,
  required String text,
}) async {
  bool matches(RuntimeStreamingPreviewState state) => state.messages.any(
        (message) =>
            message.messageId == messageId &&
            message.blocks.any((block) => block.text == text),
      );
  final reached = Completer<void>();
  final subscription = container.listen(
    runtimeStreamingPreviewStateProvider,
    (_, next) {
      if (matches(next) && !reached.isCompleted) {
        reached.complete();
      }
    },
    fireImmediately: true,
  );
  try {
    await reached.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail(
        'Timed out waiting for runtime preview "$messageId" text "$text"',
      ),
    );
  } finally {
    subscription.close();
  }
}

class GatedCompletedTurnRepository extends ChatTurnRepository {
  GatedCompletedTurnRepository(super.storage);

  final completedRead = Completer<ChatTurn>();
  final release = Completer<void>();

  @override
  Future<ChatTurn?> getTurn(int id) async {
    final turn = await super.getTurn(id);
    if (turn != null &&
        turn.status == ChatTurnStatus.completed &&
        !completedRead.isCompleted) {
      completedRead.complete(turn);
      await release.future;
    }
    return turn;
  }
}

class FakeTurnHarness extends TurnHarness {
  final DatabaseHelper databaseHelper;
  final List<ChatEvent> events;
  final List<ChatTurn> recordedTurns = [];
  final List<ChatConfig> recordedConfigs = [];
  final List<ChatConfig> resumeConfigs = [];
  final Completer<void>? afterEventsGate;
  final String? runTurnFailureCode;
  final bool runTurnCompletes;
  final List<ChatEvent> resumeAfterConfirmationEvents;
  final ChatTurnStatus? resumeAfterConfirmationFinalStatus;
  final List<ChatEvent> resumeAfterQuestionAnsweredEvents;
  final ChatTurnStatus? resumeAfterQuestionAnsweredFinalStatus;
  final List<ToolInvocation> resumeAfterConfirmationInvocations = [];
  final List<AskUserQuestionRequest> resumeAfterQuestionAnsweredRequests = [];

  FakeTurnHarness({
    required this.databaseHelper,
    required this.events,
    this.afterEventsGate,
    this.runTurnFailureCode,
    this.runTurnCompletes = false,
    this.resumeAfterConfirmationEvents = const [],
    this.resumeAfterConfirmationFinalStatus,
    this.resumeAfterQuestionAnsweredEvents = const [],
    this.resumeAfterQuestionAnsweredFinalStatus,
  }) : super(
          plannerService: AgentPlannerService(llm: createNoopBaseLlm()),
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
    recordedConfigs.add(config);
    for (final event in events) {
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

    final gate = afterEventsGate;
    if (gate != null) {
      await gate.future;
    }

    final failureCode = runTurnFailureCode;
    if (failureCode != null && turn.id != null) {
      await ChatTurnRepository(databaseHelper).markFailed(
        turn.id!,
        errorMessage: failureCode,
      );
    } else if (runTurnCompletes && turn.id != null) {
      await ChatTurnRepository(databaseHelper).markCompleted(
        turn.id!,
        finalResponseText: events.lastOrNull?.content,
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
    resumeAfterConfirmationInvocations.add(invocation);
    resumeConfigs.add(config);
    for (final event in resumeAfterConfirmationEvents) {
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
    final finalStatus = resumeAfterConfirmationFinalStatus;
    if (finalStatus == ChatTurnStatus.completed) {
      await ChatTurnRepository(databaseHelper).markCompleted(
        turnId,
        finalResponseText: resumeAfterConfirmationEvents.lastOrNull?.content,
      );
    } else if (finalStatus == ChatTurnStatus.failed) {
      await ChatTurnRepository(databaseHelper).markFailed(
        turnId,
        errorMessage: 'resume_after_confirmation_failed',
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
    resumeAfterQuestionAnsweredRequests.add(request);
    for (final event in resumeAfterQuestionAnsweredEvents) {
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
    final finalStatus = resumeAfterQuestionAnsweredFinalStatus;
    if (finalStatus == ChatTurnStatus.completed) {
      await ChatTurnRepository(databaseHelper).markCompleted(
        turnId,
        finalResponseText:
            resumeAfterQuestionAnsweredEvents.lastOrNull?.content,
      );
    } else if (finalStatus == ChatTurnStatus.failed) {
      await ChatTurnRepository(databaseHelper).markFailed(
        turnId,
        errorMessage: 'resume_after_question_failed',
      );
    }
  }
}

class CatalogSkillRuntimeService extends SkillRuntimeService {
  CatalogSkillRuntimeService({
    required this.availableCatalog,
    required this.skillByLookup,
  }) : super(
          storageService: SkillStorageService(
            rootDirectoryProvider: () async =>
                throw UnimplementedError('not used in this test'),
          ),
        );

  final List<SkillCatalogEntry> availableCatalog;
  final Map<String, SkillFixture> skillByLookup;

  @override
  Future<List<SkillCatalogEntry>> listSkillCatalogEntries() async =>
      availableCatalog;

  @override
  Future<SkillDescriptor?> loadSkillById(
    String skillId, {
    SkillInvocationSource source = SkillInvocationSource.model,
  }) async {
    final normalized = skillId.trim().toLowerCase();
    final fixture = skillByLookup[normalized];
    if (fixture == null) {
      return null;
    }
    return fixture.toDescriptor();
  }
}

class SkillFixture {
  const SkillFixture({
    required this.id,
    required this.name,
    required this.description,
    required this.bodyText,
    required this.skillRootPath,
    required this.entryFilePath,
  });

  final String id;
  final String name;
  final String description;
  final String bodyText;
  final String skillRootPath;
  final String entryFilePath;

  SkillDescriptor toDescriptor() {
    return SkillDescriptor(
      id: id,
      name: name,
      description: description,
      bodyText: bodyText,
      skillRootPath: skillRootPath,
      entryFilePath: entryFilePath,
      sourceType: SkillSourceType.localInstalled,
      isEnabled: true,
    );
  }
}
