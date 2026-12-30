import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fixturePersonalTaskProvider = LlmProviderConfig(
  id: 'personal-task-fixture',
  name: 'Personal Task Fixture',
  apiKey: 'fixture-only',
  baseUrl: 'https://personal-task.invalid/v1/responses',
  apiStyle: ApiStyle.responses,
  models: [LlmProviderModel(id: 'fixture-planner', name: 'Fixture Planner')],
);

const fixturePersonalTaskPrompt = '整理这条记录：周五交付，周四前完成核对。';
const fixturePersonalTaskAnswer = '周四前完成核对，周五交付。';
const fixturePersonalTaskPriorText = '这句话只保留在原会话。';

/// Builds identical synthetic model settings in foreground and worker engines.
Future<AppSettingsRepository> createPersonalTaskFixtureSettings() async {
  SharedPreferences.setMockInitialValues({});
  final settings = AppSettingsRepository(
    await SharedPreferences.getInstance(),
    localDefaultsLoader: () async => null,
  );
  await settings.saveProvider(fixturePersonalTaskProvider);
  return settings;
}

/// Captures a standalone plan's former model binding for upgrade coverage.
Future<TurnModelBinding> bindPersonalTaskFixtureModel(
  AppSettingsRepository settings,
) async =>
    TurnModelBinding.capture(await settings.getLlmConfig(), primary: true)!;

/// Builds a completed scheduling step and the local runtime that owns it.
Future<({int groupId, int turnId, String requestId})>
    createPersonalTaskFixtureOrigin(
  DatabaseHelper database, {
  bool withRuntime = true,
}) async {
  final groupId = await database.insertGroup(ChatGroup(title: '原会话'));
  if (withRuntime) {
    await database.insertSessionRuntimeConfig(SessionRuntimeConfig(
      groupId: groupId,
      providerId: fixturePersonalTaskProvider.id,
      modelId: fixturePersonalTaskProvider.models.single.id,
      providerStyle: ChatTurnProviderStyle.openaiResponses,
    ));
  }
  final turnId = await database.insertTurn(ChatTurn(
    groupId: groupId,
    status: ChatTurnStatus.completed,
    userInput: fixturePersonalTaskPriorText,
  ));
  await database.insertMessage(
    ChatMessage(
      text: fixturePersonalTaskPriorText,
      role: MessageRole.user,
      status: MessageStatus.completed,
    ),
    groupId,
  );
  final stepId = await database.insertTurnStep(ChatTurnStep(
    turnId: turnId,
    stepIndex: 1,
    toolName: CreatePersonalTaskToolHandler.name,
    toolArgsJson: const {},
    status: ChatTurnStepStatus.completed,
  ));
  return (groupId: groupId, turnId: turnId, requestId: '$turnId:$stepId');
}

/// A deterministic planner that records the capabilities exposed by the harness.
class PersonalTaskFixtureModel extends BaseLLM {
  PersonalTaskFixtureModel({this.respond});

  final FutureOr<ModelTurnDecision> Function()? respond;

  final requests =
      <({List<String> tools, List<String> inputs, ChatConfig config})>[];

  static const terminal = ModelTurnDecision(
    toolCalls: [],
    assistantMessage: fixturePersonalTaskAnswer,
    providerState: {},
    isTerminal: true,
  );

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) =>
      config.runtimeConfigOverride?.model ?? 'fixture-planner';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) =>
      throw StateError('Unexpected auxiliary model request');

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    requests.add((
      tools: availableTools.map((tool) => tool.name).toList(),
      inputs: carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .map((carrier) => carrier.content)
          .toList(),
      config: config,
    ));
    return respond == null ? terminal : await respond!();
  }
}
