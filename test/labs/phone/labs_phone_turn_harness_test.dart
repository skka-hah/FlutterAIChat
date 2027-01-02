import 'dart:async';

import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_providers.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/turn_harness/turn_harness_test_support.dart';
import '../../testing/testing.dart';

class _ScriptedPhoneChannel implements LabsPhoneChannel {
  _ScriptedPhoneChannel({
    required this.status,
    required this.onExecuteTool,
  });

  LabsPhoneStatus status;
  final Future<LabsPhoneToolResponse> Function(
    String tool,
    Map<String, dynamic> arguments,
  ) onExecuteTool;

  final List<({String tool, Map<String, dynamic> arguments})> executedTools =
      <({String tool, Map<String, dynamic> arguments})>[];
  final List<({String sessionId, String runId, bool cancelled})> endedRuns =
      <({String sessionId, String runId, bool cancelled})>[];

  @override
  Future<LabsPhoneStatus> getStatus() async => status;

  @override
  Future<LabsPhoneStatus> setEnabled(bool enabled) async {
    status = status.copyWith(enabled: enabled);
    return status;
  }

  @override
  Future<LabsPhoneStatus> setMode(LabsPhoneMode mode) async {
    status = status.copyWith(mode: mode);
    return status;
  }

  @override
  Future<LabsPhoneStatus> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    status = status.copyWith(
      guideStyle: guideStyle ?? status.guideStyle,
      ttsEnabled: ttsEnabled ?? status.ttsEnabled,
      autoReturnAfterQuery:
          autoReturnAfterQuery ?? status.autoReturnAfterQuery,
    );
    return status;
  }

  @override
  Future<LabsPhoneStatus> updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) =>
      setGuidePreferences(
        guideStyle: guideStyle,
        ttsEnabled: ttsEnabled,
        autoReturnAfterQuery: autoReturnAfterQuery,
      );

  @override
  Future<List<LabsInstalledApp>> listInstalledApps({String? query}) async =>
      const <LabsInstalledApp>[];

  @override
  Future<bool> clearGuide() async => true;

  @override
  Future<LabsPhonePolicyUpdateResult> setPolicies(
    LabsPhonePolicies policies,
  ) async {
    status = status.copyWith(policies: policies);
    return LabsPhonePolicyUpdateResult(ok: true, status: status);
  }

  @override
  Future<bool> openSettings(LabsPhoneSettingsTarget target) async => true;

  @override
  Future<LabsPhoneSelfCheckReport> runSelfCheck() async =>
      const LabsPhoneSelfCheckReport(ok: true, checks: []);

  @override
  Future<LabsPhoneToolResponse> executeTool({
    required String tool,
    required Map<String, dynamic> arguments,
    required String sessionId,
    required String runId,
    required String callId,
  }) async {
    executedTools.add((tool: tool, arguments: arguments));
    return onExecuteTool(tool, arguments);
  }

  @override
  Future<bool> endRun({
    required String sessionId,
    required String runId,
    bool cancelled = false,
  }) async {
    endedRuns.add((sessionId: sessionId, runId: runId, cancelled: cancelled));
    return true;
  }

  @override
  Future<bool> stopActiveTask() async => true;

  @override
  Future<bool> resumeHandoff() async => true;

  @override
  Future<bool> submitInterjection(String text) async => true;

  @override
  Stream<Map<String, dynamic>> events() =>
      const Stream<Map<String, dynamic>>.empty();
}

FakeBaseLLM _scriptedLlm(List<ModelTurnDecision> decisions) =>
    FakeBaseLLM(modelName: 'gpt-5.4', plannedDecisions: decisions);

Future<
    ({
      List<ChatEvent> events,
      InMemoryChatTurnRepository turnRepo,
      InMemoryChatEventRepository eventRepo,
    })> _runPhoneTurn({
  required _ScriptedPhoneChannel channel,
  required FakeBaseLLM llm,
  required String userInput,
  int groupId = 1,
  Future<void> Function(AgentRunManager runManager, AgentRun owner)?
      onStarted,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final settingsRepo = AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => null,
  );
  final toolPolicyService = ToolPolicyService(repository: settingsRepo);

  final container = ProviderContainer(
    overrides: [
      ...labsOverrides(),
      labsPhoneChannelProvider.overrideWithValue(channel),
    ],
  );
  addTearDown(container.dispose);
  await container.read(labsPhoneStatusProvider.notifier).refresh();

  final runManager = AgentRunManager();
  final storage = NoopChatStorage();
  final turnRepo = InMemoryChatTurnRepository();
  final eventRepo = InMemoryChatEventRepository();
  final collectedEvents = <ChatEvent>[];

  final run = runManager.start(
    groupId: groupId,
    execute: (owner) async {
      bool ownsExecution() =>
          owner.phase == AgentRunPhase.running &&
          identical(runManager.mainTurnForGroup(groupId), owner);

      final productToolsFactory = container.read(productToolHandlersProvider)!;
      final productTurnCleanup = container.read(productTurnCleanupProvider)!;
      final productRuntimeContext =
          container.read(productRuntimeContextProvider)!;

      final sessionId = 'group_$groupId';
      final runId = 'run_${owner.runId}';
      final phoneHandlers = productToolsFactory(
        groupId: groupId,
        sessionId: sessionId,
        runId: runId,
        ownerActive: ownsExecution,
        ownerCancellation: owner.cancellationRequested,
      );

      // Mirror start_app.dart cleanup wiring.
      var cleanedUp = false;
      void triggerProductCleanup({required bool cancelled}) {
        if (cleanedUp) return;
        cleanedUp = true;
        unawaited(
          productTurnCleanup(
            sessionId: sessionId,
            runId: runId,
            cancelled: cancelled,
          ),
        );
      }

      unawaited(
        owner.cancellationRequested
            .then<void>((_) => triggerProductCleanup(cancelled: true)),
      );
      unawaited(
        owner.done.then<void>(
          (_) => triggerProductCleanup(cancelled: owner.isCancellationRequested),
          onError: (Object _) =>
              triggerProductCleanup(cancelled: owner.isCancellationRequested),
        ),
      );

      final registry = ToolRuntimeRegistry(handlers: phoneHandlers);
      final toolCallService = ToolCallService(
        runtimeRegistry: registry,
        toolExecutor: ToolExecutor(chatStorage: storage),
        toolPolicyService: toolPolicyService,
      );
      final runtimeUserContextService = RuntimeUserContextService(
        nowProvider: () => DateTime.utc(2027, 1, 2, 10, 0),
        platformContextProvider: () =>
            const ['Current runtime platform: Android app.'],
        additionalSectionsProvider: productRuntimeContext,
      );
      final chatService = ChatService(llm: llm);
      final sessionContextService = SessionContextService(
        chatTurnRepository: turnRepo,
        chatEventRepository: eventRepo,
        snapshotRepository: SessionContextSnapshotRepository(storage),
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: SessionTokenBudgetService(),
        summaryService:
            SessionSummaryService(summaryGenerator: (_) async => 'sum'),
        chatService: chatService,
        runtimeUserContextService: runtimeUserContextService,
        settingsRepository: settingsRepo,
      );

      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: toolPolicyService,
          availableTools: registry.getDefinitionsForPlatform('android'),
        ),
        turnRepository: turnRepo,
        eventRepository: eventRepo,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepo,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: toolCallService,
        chatStorage: storage,
        sessionContextService: sessionContextService,
        limits: const AgentLoopLimits(maxIterations: 6),
      );

      final turnId = await turnRepo.createTurn(
        ChatTurn(
          id: 1,
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: userInput,
        ),
      );
      owner.bindTurn(turnId);
      final turn = (await turnRepo.getTurn(turnId))!;
      if (onStarted != null) {
        unawaited(onStarted(runManager, owner));
      }
      await for (final event in harness.runTurn(
        turn: turn,
        config: ChatConfig(systemPrompt: ''),
      )) {
        collectedEvents.add(event);
      }
      return owner.isCancellationRequested
          ? AgentRunOutcome.cancelled
          : AgentRunOutcome.completed;
    },
  )!;

  await run.done;
  await pumpEventQueue();
  return (
    events: collectedEvents,
    turnRepo: turnRepo,
    eventRepo: eventRepo,
  );
}

String _flattenCarriersText(List<PlannerContextCarrier> carriers) {
  final buffer = StringBuffer();
  for (final carrier in carriers) {
    if (carrier is SyntheticCarrier) {
      buffer.writeln(carrier.content);
    } else if (carrier is RawAssistantCarrier) {
      buffer.writeln(carrier.rawJson.toString());
    }
  }
  return buffer.toString();
}

void main() {
  group('L3 Labs Phone TurnHarness integration', () {
    test(
        'guide mode injects # phoneCoPilot context and completes phone_screen -> phone_guide(USER_ACTED) -> summary',
        () async {
      final channel = _ScriptedPhoneChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          mode: LabsPhoneMode.guide,
          guideStyle: LabsGuideStyle.spotlight,
          ttsEnabled: true,
        ),
        onExecuteTool: (tool, args) async {
          if (tool == 'phone_screen') {
            return const LabsPhoneToolResponse(
              ok: true,
              text:
                  '[EXTERNAL_SCREEN_DATA]\napp=商城\n[1] 筛选\n[/EXTERNAL_SCREEN_DATA]',
              data: {'appName': '商城', 'screenId': 'scr_g1'},
              screenId: 'scr_g1',
              foregroundPackage: 'com.example.shop',
            );
          }
          if (tool == 'phone_guide') {
            return const LabsPhoneToolResponse(
              ok: true,
              text: 'User completed guided step.',
              data: {
                'guideStatus': 'USER_ACTED',
                'screenId': 'scr_g2',
              },
              screenId: 'scr_g2',
              foregroundPackage: 'com.example.shop',
            );
          }
          return const LabsPhoneToolResponse(ok: false, text: 'unexpected');
        },
      );

      final llm = _scriptedLlm([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_scr_1',
              toolName: 'phone_screen',
              arguments: {},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_g1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_guide_1',
              toolName: 'phone_guide',
              arguments: {
                'instruction': '请点击右上角筛选按钮',
                'step_label': '1/2',
                'style': 'spotlight',
                'target_id': 1,
                'wait_for_user': true,
                'annotations': [
                  {
                    'kind': 'rect',
                    'bounds': {'left': 100, 'top': 120, 'right': 400, 'bottom': 220},
                    'label': '点这里',
                  },
                ],
              },
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_g2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '太棒了，你已经成功打开筛选面板！',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_g3'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);

      final runResult = await _runPhoneTurn(
        channel: channel,
        llm: llm,
        userInput: '教我怎么筛选商品',
      );
      final events = runResult.events;

      // 1. Runtime context injected # phoneCoPilot with guide mode rules.
      final firstRoundPrompt = _flattenCarriersText(
        llm.planDecisionCalls.map((c) => c.carriers).toList().first,
      );
      expect(firstRoundPrompt, contains('# phoneCoPilot'));
      expect(firstRoundPrompt, contains('Active mode: guide'));
      expect(firstRoundPrompt, contains('phone_guide'));
      expect(firstRoundPrompt, contains('Guide style: spotlight'));
      expect(firstRoundPrompt, contains('Voice guidance (TTS): enabled'));

      // 2. Map geometry in phone_guide normalized to canonical List wire args.
      expect(channel.executedTools.map((c) => c.tool).toList(), [
        'phone_screen',
        'phone_guide',
      ]);
      final guideWireAnn =
          (channel.executedTools[1].arguments['annotations'] as List).single
              as Map<String, dynamic>;
      expect(guideWireAnn['bounds'], equals([100, 120, 400, 220]));

      // 3. Crisp Chinese timeline summary recorded for USER_ACTED guide result.
      final guideResultEvent = events.firstWhere(
        (e) =>
            e.eventType == ChatEventType.toolResult &&
            e.payloadJson?['toolName'] == 'phone_guide',
      );
      expect(guideResultEvent.content, '用户已完成指引 · 1/2');

      // 4. Final answer emitted and normal cleanup ran with cancelled: false.
      expect(
        events.where((e) => e.eventType == ChatEventType.finalAnswer).single.content,
        '太棒了，你已经成功打开筛选面板！',
      );
      expect(channel.endedRuns, hasLength(1));
      expect(channel.endedRuns.single.cancelled, isFalse);
    });

    test(
        'auto mode passes ephemeral visual observation to next planner turn without leaking base64 to persisted transcript',
        () async {
      const secretBase64 = 'FAKE_SCREENSHOT_JPEG_BASE64_DO_NOT_PERSIST';
      final channel = _ScriptedPhoneChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          mode: LabsPhoneMode.auto,
        ),
        onExecuteTool: (tool, args) async {
          if (tool == 'phone_screen') {
            return const LabsPhoneToolResponse(
              ok: true,
              text:
                  '[EXTERNAL_SCREEN_DATA]\napp=美团\n[7] 立即下单\n[/EXTERNAL_SCREEN_DATA]',
              data: {
                'appName': '美团',
                'imageBase64': secretBase64,
                'imageMime': 'image/jpeg',
                'imageWidth': 720,
                'imageHeight': 1280,
                'somAnnotated': true,
              },
              screenId: 'scr_auto_1',
              foregroundPackage: 'com.sankuai.meituan',
            );
          }
          if (tool == 'phone_tap') {
            return const LabsPhoneToolResponse(
              ok: true,
              text: 'Tapped element [7] 立即下单',
              data: {'targetLabel': '立即下单'},
              screenId: 'scr_auto_2',
              foregroundPackage: 'com.sankuai.meituan',
            );
          }
          return const LabsPhoneToolResponse(ok: false, text: 'unexpected');
        },
      );

      final llm = _scriptedLlm([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_vis_1',
              toolName: 'phone_screen',
              arguments: {'image': true, 'som': true},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_a1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_tap_1',
              toolName: 'phone_tap',
              arguments: {'screen': 'scr_auto_1', 'id': 7},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_a2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '已为你点击「立即下单」。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_a3'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);

      final runResult = await _runPhoneTurn(
        channel: channel,
        llm: llm,
        userInput: '帮我截屏看看然后点击立即下单',
      );

      // 1. Round 1 received # phoneCoPilot in auto mode.
      expect(
        _flattenCarriersText(llm.planDecisionCalls.map((c) => c.carriers).toList().first),
        contains('Active mode: auto'),
      );

      // 2. Round 2 received the EphemeralVisualObservation attached to tool_result carrier.
      final round2Carriers = llm.planDecisionCalls.map((c) => c.carriers).toList()[1];
      final visualToolCarrier = round2Carriers
          .whereType<SyntheticCarrier>()
          .firstWhere(
            (c) =>
                c.role == SyntheticRole.toolResult &&
                c.toolCallId == 'call_vis_1',
          );
      expect(visualToolCarrier.attachments, hasLength(1));
      final visualAttachment = visualToolCarrier.attachments.single;
      expect(
        visualAttachment.providerFileRefJson?['data_url'],
        'data:image/jpeg;base64,$secretBase64',
      );
      expect(
        visualAttachment.providerFileRefJson?['ephemeralVisualObservation'],
        isTrue,
      );
      expect(visualAttachment.providerFileRefJson?['somAnnotated'], isTrue);
      expect(visualToolCarrier.content, isNot(contains(secretBase64)));

      // 3. Persisted ChatEvents never contain raw base64 bytes.
      for (final persistedEvent in runResult.eventRepo.events) {
        expect(persistedEvent.content ?? '', isNot(contains(secretBase64)));
        expect(
          persistedEvent.payloadJson?.toString() ?? '',
          isNot(contains(secretBase64)),
        );
      }

      expect(channel.executedTools.map((c) => c.tool).toList(), [
        'phone_screen',
        'phone_tap',
      ]);
    });

    test(
        'guide_readonly mode injects readonly constraint and handles READONLY_MODE_BLOCKED gracefully',
        () async {
      final channel = _ScriptedPhoneChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          mode: LabsPhoneMode.guideReadonly,
        ),
        onExecuteTool: (tool, args) async {
          if (tool == 'phone_tap') {
            return const LabsPhoneToolResponse(
              ok: false,
              text:
                  'Action phone_tap is blocked in read-only guide mode (guide_readonly).',
              errorCode: 'READONLY_MODE_BLOCKED',
            );
          }
          if (tool == 'phone_guide') {
            return const LabsPhoneToolResponse(
              ok: true,
              text: 'Guide overlay displayed (non-blocking).',
              data: {'guideStatus': 'NON_BLOCKING'},
            );
          }
          return const LabsPhoneToolResponse(ok: false, text: 'unexpected');
        },
      );

      final llm = _scriptedLlm([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_ro_tap',
              toolName: 'phone_tap',
              arguments: {'id': 1},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_ro1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_ro_guide',
              toolName: 'phone_guide',
              arguments: {
                'instruction': '请手动点击按钮 1',
                'wait_for_user': false,
              },
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_ro2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '当前为只读领航模式，我已在屏幕上为你标出按钮位置。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_ro3'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);

      final runResult = await _runPhoneTurn(
        channel: channel,
        llm: llm,
        userInput: '帮我点一下按钮',
      );
      final events = runResult.events;

      final firstRoundPrompt = _flattenCarriersText(
        llm.planDecisionCalls.map((c) => c.carriers).toList().first,
      );
      expect(firstRoundPrompt, contains('Active mode: guide_readonly'));
      expect(firstRoundPrompt, contains('hard-blocked'));

      final blockedEvent = events.firstWhere(
        (e) =>
            (e.eventType == ChatEventType.toolError ||
                e.eventType == ChatEventType.toolResult) &&
            e.payloadJson?['toolName'] == 'phone_tap',
      );
      expect(blockedEvent.eventType, ChatEventType.toolError);
      expect(blockedEvent.content, '当前为只读指引模式，已禁止操控');
      expect(
        events.where((e) => e.eventType == ChatEventType.finalAnswer).single.content,
        contains('只读领航模式'),
      );
    });

    test('turn cancellation invokes ProductTurnCleanup with cancelled: true',
        () async {
      final toolStarted = Completer<void>();
      final neverReturns = Completer<LabsPhoneToolResponse>();
      final channel = _ScriptedPhoneChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          mode: LabsPhoneMode.auto,
        ),
        onExecuteTool: (tool, args) {
          if (!toolStarted.isCompleted) toolStarted.complete();
          return neverReturns.future;
        },
      );

      final llm = _scriptedLlm([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_hang_1',
              toolName: 'phone_handoff',
              arguments: {'reason': '请输入登录验证码'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_c1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '已停止。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_c2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);

      final runResult = await _runPhoneTurn(
        channel: channel,
        llm: llm,
        userInput: '登录账号',
        onStarted: (runManager, owner) async {
          await toolStarted.future;
          runManager.cancel(owner.runId);
        },
      );
      final events = runResult.events;

      expect(channel.endedRuns, isNotEmpty);
      expect(
        channel.endedRuns.every((call) => call.cancelled),
        isTrue,
        reason: 'All endRun calls during cancellation must pass cancelled: true',
      );
      final stoppedToolEvent = events.firstWhere(
        (e) =>
            (e.eventType == ChatEventType.toolError ||
                e.eventType == ChatEventType.toolResult) &&
            e.payloadJson?['toolName'] == 'phone_handoff',
      );
      expect(stoppedToolEvent.eventType, ChatEventType.toolError);
      expect(stoppedToolEvent.payloadJson?['status'], 'failure');
    });
  });
}
