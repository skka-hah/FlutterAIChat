import 'dart:async';

import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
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

/// Captures the approved model through the same settings path as the app.
Future<TurnModelBinding> bindPersonalTaskFixtureModel(
  AppSettingsRepository settings,
) async =>
    TurnModelBinding.capture(await settings.getLlmConfig(), primary: true)!;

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
  String getModelName(ChatConfig config) => 'fixture-planner';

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
