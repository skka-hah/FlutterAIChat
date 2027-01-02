import 'dart:async';

import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_tool_handlers.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/tool/ephemeral_visual_observation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLabsPhoneChannel implements LabsPhoneChannel {
  _FakeLabsPhoneChannel({
    LabsPhoneStatus? initialStatus,
    this.nextToolResponse,
  }) : status = initialStatus ?? const LabsPhoneStatus(enabled: true);

  LabsPhoneStatus status;
  LabsPhoneToolResponse? nextToolResponse;
  Completer<LabsPhoneToolResponse>? pendingExecuteCompleter;
  final List<Map<String, dynamic>> toolCalls = <Map<String, dynamic>>[];
  final List<({String sessionId, String runId, bool cancelled})> endedRuns =
      <({String sessionId, String runId, bool cancelled})>[];
  final StreamController<Map<String, dynamic>> eventController =
      StreamController<Map<String, dynamic>>.broadcast();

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
    toolCalls.add({
      'tool': tool,
      'arguments': arguments,
      'sessionId': sessionId,
      'runId': runId,
      'callId': callId,
    });
    if (pendingExecuteCompleter != null) {
      return pendingExecuteCompleter!.future;
    }
    return nextToolResponse ??
        const LabsPhoneToolResponse(
          ok: true,
          text: '[EXTERNAL_SCREEN_DATA]\napp=美团\n[/EXTERNAL_SCREEN_DATA]',
          data: {'appName': '美团'},
          screenId: 'scr_1',
          foregroundPackage: 'com.sankuai.meituan',
        );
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
  Stream<Map<String, dynamic>> events() => eventController.stream;

  Future<void> dispose() => eventController.close();
}

void main() {
  group('LabsPhoneToolHandlers catalog and schemas', () {
    test('exposes all 13 fixed tools with valid descriptions and schemas', () {
      final channel = _FakeLabsPhoneChannel();
      addTearDown(channel.dispose);
      final handlers = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 'group_1',
        runId: 'run_1',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );

      expect(
        handlers.map((h) => h.definition.name).toList(),
        equals(labsPhoneToolNames),
      );
      expect(handlers, hasLength(13));

      for (final handler in handlers) {
        final def = handler.definition;
        expect(def.name, startsWith('phone_'));
        expect(def.descriptionForModel.trim(), isNotEmpty);
        expect(def.resolveDescriptionForModel(PromptLocale.english).trim(),
            isNotEmpty);
        expect(def.resolveDescriptionForModel(PromptLocale.chinese).trim(),
            isNotEmpty);
        expect(def.argumentSchema, isNotNull);
        final schema = def.toPlannerJsonSchema();
        expect(schema['type'], 'object');
        expect(schema['properties'], isA<Map<String, dynamic>>());
        expect(def.supportedPlatforms, equals(const ['android']));
        expect(def.isConcurrencySafe, isFalse);
        expect(def.requiresConfirmation, isFalse);
      }
    });

    test('argument normalization validates and normalizes tool arguments',
        () async {
      final channel = _FakeLabsPhoneChannel();
      addTearDown(channel.dispose);
      final byName = <String, ToolHandler>{
        for (final handler in buildLabsPhoneToolHandlers(
          channel: channel,
          sessionId: 'group_1',
          runId: 'run_1',
          ownerActive: () => true,
          ownerCancellation: Completer<void>().future,
        ))
          handler.definition.name: handler,
      };
      final now = DateTime.utc(2026, 1, 1);

      Future<dynamic> normalize(String tool, Map<String, dynamic> raw) =>
          byName[tool]!.normalizeArguments(
            rawArguments: raw,
            userMessage: 'test',
            history: const [],
            now: now,
          );

      // phone_open
      expect((await normalize('phone_open', {})).isValid, isFalse);
      expect(
        (await normalize('phone_open', {'app': '美团', 'url': 'https://a.com'}))
            .isValid,
        isFalse,
      );
      final openOk = await normalize('phone_open', {'app': '  美团 '});
      expect(openOk.isValid, isTrue);
      expect(openOk.normalizedArguments, {'app': '美团'});

      // phone_intent
      expect((await normalize('phone_intent', {})).isValid, isFalse);
      final intentOk = await normalize(
        'phone_intent',
        {'kind': 'MAP', 'args': {'query': '星巴克'}},
      );
      expect(intentOk.isValid, isTrue);
      expect(intentOk.normalizedArguments, {
        'kind': 'map',
        'args': {'query': '星巴克'},
      });

      // phone_tap
      expect((await normalize('phone_tap', {})).isValid, isFalse);
      expect((await normalize('phone_tap', {'x': 120})).isValid, isFalse);
      final tapOk = await normalize('phone_tap', {'screen': 's1', 'id': 3});
      expect(tapOk.isValid, isTrue);
      expect(tapOk.normalizedArguments, {'screen': 's1', 'id': 3});

      // phone_type
      expect((await normalize('phone_type', {})).isValid, isFalse);
      final typeOk = await normalize('phone_type', {'text': '咖啡', 'submit': true});
      expect(typeOk.isValid, isTrue);
      expect(typeOk.normalizedArguments, {'text': '咖啡', 'submit': true});

      // phone_scroll
      expect((await normalize('phone_scroll', {'direction': 'diagonal'})).isValid,
          isFalse);
      final scrollOk =
          await normalize('phone_scroll', {'direction': 'DOWN'});
      expect(scrollOk.isValid, isTrue);
      expect(scrollOk.normalizedArguments, {'direction': 'down'});

      // phone_key
      expect((await normalize('phone_key', {'key': 'power'})).isValid, isFalse);
      final keyOk = await normalize('phone_key', {'key': 'BACK'});
      expect(keyOk.isValid, isTrue);
      expect(keyOk.normalizedArguments, {'key': 'back'});

      // phone_collect
      expect((await normalize('phone_collect', {'max_pages': 99})).isValid, isFalse);
      final collectOk =
          await normalize('phone_collect', {'max_pages': 3, 'direction': 'down'});
      expect(collectOk.isValid, isTrue);
      expect(collectOk.normalizedArguments, {'max_pages': 3, 'direction': 'down'});

      // phone_run
      expect((await normalize('phone_run', {'steps': []})).isValid, isFalse);
      expect(
        (await normalize('phone_run', {
          'steps': [
            {'action': 'unknown'}
          ]
        }))
            .isValid,
        isFalse,
      );
      final runOk = await normalize('phone_run', {
        'steps': [
          {'action': 'TAP', 'on': {'text': '搜索'}},
          {'action': 'type', 'text': '奶茶'},
        ],
      });
      expect(runOk.isValid, isTrue);
      expect((runOk.normalizedArguments['steps'] as List), hasLength(2));

      // phone_handoff
      expect((await normalize('phone_handoff', {'reason': '  '})).isValid, isFalse);
      final handoffOk = await normalize(
        'phone_handoff',
        {'reason': '请完成短信验证', 'packageName': 'com.sankuai.meituan'},
      );
      expect(handoffOk.isValid, isTrue);
      expect(handoffOk.normalizedArguments, {
        'reason': '请完成短信验证',
        'packageName': 'com.sankuai.meituan',
      });

      // phone_screen (L3 image + som)
      expect((await normalize('phone_screen', {'image': 'yes'})).isValid, isFalse);
      expect((await normalize('phone_screen', {'som': 1})).isValid, isFalse);
      final screenL3 = await normalize('phone_screen', {'ocr': true, 'image': true, 'som': true});
      expect(screenL3.isValid, isTrue);
      expect(screenL3.normalizedArguments, {'ocr': true, 'image': true, 'som': true});

      // phone_guide (semantic + freeform annotations)
      expect((await normalize('phone_guide', {})).isValid, isFalse);
      expect((await normalize('phone_guide', {'id': 4})).isValid, isFalse);
      expect((await normalize('phone_guide', {'instruction': '点这里', 'style': 'glow'})).isValid, isFalse);
      final guideSemantic = await normalize('phone_guide', {
        'screen': 'scr_1', 'id': 5, 'style': 'SPOTLIGHT',
        'instruction': '点击结算按钮', 'speak': '请点击右下角结算按钮',
        'stepLabel': '第 2/3 步', 'scrollHint': 'DOWN',
        'scrollTargetKeywords': ['结算', ' 去支付 ', '结算'],
        'waitForUser': true, 'timeoutMs': 15000,
      });
      expect(guideSemantic.isValid, isTrue);
      expect(guideSemantic.normalizedArguments, {
        'screen': 'scr_1', 'id': 5, 'style': 'spotlight',
        'instruction': '点击结算按钮', 'speak': '请点击右下角结算按钮',
        'step_label': '第 2/3 步', 'scroll_hint': 'down',
        'scroll_target_keywords': ['结算', '去支付'],
        'wait_for_user': true, 'timeout_ms': 15000,
      });

      expect((await normalize('phone_guide', {'annotations': [{'kind': 'triangle'}]})).isValid, isFalse);
      final guideFreeform = await normalize('phone_guide', {
        'screen': 'scr_2',
        'annotations': [
          {
            'kind': 'RECT', 'elementId': 3, 'brush': 'HIGHLIGHTER',
            'color': 'PRIMARY', 'typography': 'TITLE', 'badge': '1',
            'label': '搜索入口', 'spotlight': true, 'ttlMs': 4000,
          },
          {'kind': 'arrow', 'from': {'x': 100, 'y': 200}, 'to': {'x': 300, 'y': 400}, 'brush': 'laser', 'color': 'warning'},
          {'kind': 'polyline', 'points': [{'x': 10, 'y': 20}, {'x': 30, 'y': 40}], 'brush': 'dashed', 'color': 'info'},
        ],
      });
      expect(guideFreeform.isValid, isTrue);
      final annotations = guideFreeform.normalizedArguments['annotations'] as List;
      expect(annotations, hasLength(3));
      expect(annotations[0]['kind'], 'rect');
      expect(annotations[0]['element_id'], 3);
      expect(annotations[0]['brush'], 'highlighter');
      expect(annotations[0]['color'], 'primary');
      expect(annotations[0]['typography'], 'title');
      expect(annotations[0]['ttl_ms'], 4000);
      expect(annotations[1]['from'], [100, 200]);
      expect(annotations[1]['to'], [300, 400]);
      expect(annotations[2]['points'], [
        [10, 20],
        [30, 40],
      ]);

      // phone_guide_clear
      final clearOk = await normalize('phone_guide_clear', {});
      expect(clearOk.isValid, isTrue);
      expect(clearOk.normalizedArguments, isEmpty);
    });

    test('executes via channel with caller attribution and respects cancellation',
        () async {
      final channel = _FakeLabsPhoneChannel(
        nextToolResponse: const LabsPhoneToolResponse(
          ok: true,
          text:
              '[EXTERNAL_SCREEN_DATA]\npackage=com.sankuai.meituan\n[el_1] 外卖\n[/EXTERNAL_SCREEN_DATA]',
          data: {'appName': '美团'},
          screenId: 'screen_42',
          foregroundPackage: 'com.sankuai.meituan',
        ),
      );
      addTearDown(channel.dispose);
      var active = true;
      final handlers = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 'group_7',
        runId: 'run_99',
        ownerActive: () => active,
        ownerCancellation: Completer<void>().future,
      );
      final openHandler =
          handlers.firstWhere((h) => h.definition.name == 'phone_open');

      final result = await openHandler.execute(
        ToolExecutionContext(
          groupId: 7,
          toolName: 'phone_open',
          arguments: const {'app': '美团'},
          history: const [],
          now: DateTime.utc(2026, 1, 1),
          callId: 'call_abc',
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已打开 美团');
      expect(result.data['screenId'], 'screen_42');
      expect(result.data['foregroundPackage'], 'com.sankuai.meituan');
      expect(result.data['output'], contains('[EXTERNAL_SCREEN_DATA]'));
      expect(channel.toolCalls, hasLength(1));
      expect(channel.toolCalls.single, {
        'tool': 'phone_open',
        'arguments': {'app': '美团'},
        'sessionId': 'group_7',
        'runId': 'run_99',
        'callId': 'call_abc',
      });

      // Inactive owner short-circuits without invoking native channel.
      active = false;
      final stopped = await openHandler.execute(
        ToolExecutionContext(
          groupId: 7,
          toolName: 'phone_open',
          arguments: const {'app': '美团'},
          history: const [],
          now: DateTime.utc(2026, 1, 1),
          callId: 'call_stopped',
        ),
      );
      expect(stopped.status, ToolExecutionStatus.failure);
      expect(stopped.isSkipped, isTrue);
      expect(channel.toolCalls, hasLength(1));
    });

    test('unblocks immediately and calls endRun when ownerCancellation fires mid-tool',
        () async {
      final hanging = Completer<LabsPhoneToolResponse>();
      final channel = _FakeLabsPhoneChannel()
        ..pendingExecuteCompleter = hanging;
      addTearDown(channel.dispose);
      final cancellation = Completer<void>();
      final handlers = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 'group_8',
        runId: 'run_cancel',
        ownerActive: () => !cancellation.isCompleted,
        ownerCancellation: cancellation.future,
      );
      final handoffHandler =
          handlers.firstWhere((h) => h.definition.name == 'phone_handoff');

      final pendingResult = handoffHandler.execute(
        ToolExecutionContext(
          groupId: 8,
          toolName: 'phone_handoff',
          arguments: const {'reason': 'Complete 2FA'},
          history: const [],
          now: DateTime.utc(2026, 1, 1),
          callId: 'call_handoff',
        ),
      );

      // Cancel while native executeTool is still blocked on handoff.
      cancellation.complete();
      final result = await pendingResult;

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.isSkipped, isTrue);
      expect(channel.endedRuns, [
        (sessionId: 'group_8', runId: 'run_cancel', cancelled: true),
      ]);
    });

    test('phone_guide maps guideStatus and outcome flags to crisp Chinese summaries',
        () async {
      final scenarios = <(Map<String, dynamic>, String)>[
        ({'guideStatus': 'USER_ACTED'}, '用户已完成指引 · 1/3'),
        ({'userCompleted': true}, '用户已完成指引 · 1/3'),
        (
          {'guideStatus': 'TARGET_REVEALED', 'matchedElementText': '提交订单'},
          '已滑出目标 · 提交订单',
        ),
        ({'targetRevealed': true}, '已滑出目标元素'),
        ({'guideStatus': 'DELEGATE_STEP', 'delegated': true}, '已代点指引步骤'),
        ({'autoStepped': true}, '已代点指引步骤'),
        ({'guideStatus': 'SWITCH_TO_AUTO'}, '已切换为全自动模式'),
        ({'switchedToAuto': true}, '已切换为全自动模式'),
        ({'guideStatus': 'NEED_CLARIFICATION'}, '用户请求补充说明'),
        ({'guideStatus': 'TIMEOUT'}, '等待用户操作超时'),
        ({'timeout': true}, '等待用户操作超时'),
        ({'interjection': '换一家店'}, '收到用户插话，调整指引'),
        ({'guideStatus': 'NON_BLOCKING'}, '已展示指引 · 1/3'),
      ];

      for (final (data, expectedSummary) in scenarios) {
        final channel = _FakeLabsPhoneChannel(
          nextToolResponse: LabsPhoneToolResponse(
            ok: true,
            text: 'ok',
            data: data,
          ),
        );
        addTearDown(channel.dispose);
        final guideHandler = buildLabsPhoneToolHandlers(
          channel: channel,
          sessionId: 'group_sum',
          runId: 'run_sum',
          ownerActive: () => true,
          ownerCancellation: Completer<void>().future,
        ).firstWhere((h) => h.definition.name == 'phone_guide');

        final result = await guideHandler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: 'phone_guide',
            arguments: const {'instruction': '点这里', 'step_label': '1/3'},
            history: const [],
            now: DateTime.utc(2027, 1, 2),
            callId: 'call_sum',
          ),
        );
        expect(result.status, ToolExecutionStatus.success);
        expect(result.summary, expectedSummary, reason: 'data=$data');
      }
    });

    test('projects external screen data and never fabricates success on failure',
        () {
      const projector = ToolResultContextProjector();
      const screenPayload =
          '[EXTERNAL_SCREEN_DATA]\npackage=com.taobao.taobao\n[e1] 搜索\n[/EXTERNAL_SCREEN_DATA]';

      final successProjection = projector.projectToContextText(
        const ToolResult(
          toolName: 'phone_screen',
          status: ToolExecutionStatus.success,
          summary: '已读取屏幕 · 淘宝',
          data: {
            'output': screenPayload,
            'screenId': 'scr_9',
          },
        ),
      );
      expect(successProjection, equals(screenPayload));

      final screenOutputPreferred = projector.projectToContextText(
        const ToolResult(
          toolName: 'phone_tap',
          status: ToolExecutionStatus.success,
          summary: '已点击 搜索',
          data: {
            'screenOutput': screenPayload,
            'output': 'fallback',
          },
        ),
      );
      expect(screenOutputPreferred, equals(screenPayload));

      final failureProjection = projector.projectToContextText(
        const ToolResult(
          toolName: 'phone_tap',
          status: ToolExecutionStatus.failure,
          summary: '点击目标失败',
          errorMessage: 'a11y_disconnected',
          data: {
            'output': 'Accessibility service is not connected.',
          },
        ),
      );
      expect(failureProjection, startsWith('phone_tap failed: a11y_disconnected'));
      expect(
        failureProjection,
        contains('Accessibility service is not connected.'),
      );
    });

    test('phone_screen(image: true) keeps summary clean, never leaks base64 into projector, and routes L3 sliding window by model vision capability',
        () async {
      const fakeBase64 = 'FAKE_JPEG_BASE64_PAYLOAD_SHOULD_NEVER_LEAK';
      final channel = _FakeLabsPhoneChannel(
        nextToolResponse: const LabsPhoneToolResponse(
          ok: true,
          text: '[EXTERNAL_SCREEN_DATA]\napp=美团\n[1] 搜索\n[/EXTERNAL_SCREEN_DATA]',
          data: {
            'appName': '美团',
            'imageBase64': fakeBase64,
            'imageMime': 'image/jpeg',
            'imageWidth': 720,
            'imageHeight': 1080,
            'somAnnotated': true,
          },
          screenId: 'scr_img_1',
          foregroundPackage: 'com.sankuai.meituan',
        ),
      );
      addTearDown(channel.dispose);
      final handlers = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 'group_1',
        runId: 'run_l3',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );
      final screenHandler =
          handlers.firstWhere((h) => h.definition.name == 'phone_screen');
      final result = await screenHandler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'phone_screen',
          arguments: const {'image': true, 'som': true},
          history: const [],
          now: DateTime.utc(2027, 1, 1),
          callId: 'call_img_1',
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已截屏查看 · 美团');
      expect(result.summary, isNot(contains(fakeBase64)));

      // ToolResultContextProjector never dumps base64 and adds concise marker.
      const projector = ToolResultContextProjector();
      final projected = projector.projectToContextText(result)!;
      expect(projected, isNot(contains(fakeBase64)));
      expect(projected, contains('[visual screenshot attached: 720x1080, SoM]'));

      // Stripping before DB persistence removes imageBase64 while retaining marker.
      final persisted = EphemeralVisualObservation.stripFromToolResult(result);
      expect(persisted.data.containsKey('imageBase64'), isFalse);
      expect(persisted.data['hasVisualImage'], isTrue);
      expect(
        projector.projectToContextText(persisted),
        contains('[visual screenshot attached: 720x1080, SoM]'),
      );

      // Sliding window keeps only latest 2 frames and omits images for text-only models.
      final buffer = EphemeralToolVisualBuffer(maxFrames: 2);
      for (var i = 1; i <= 3; i++) {
        buffer.record(
          EphemeralVisualObservation(
            toolCallId: 'call_$i',
            toolName: 'phone_screen',
            mimeType: 'image/jpeg',
            base64Data: 'IMG_$i',
            width: 720,
            height: 1080,
          ),
        );
      }
      final baseCarriers = <PlannerContextCarrier>[
        const SyntheticCarrier.user('看看屏幕'),
        RawAssistantCarrier(
          apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          rawJson: {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              for (var i = 1; i <= 3; i++)
                {
                  'id': 'call_$i',
                  'type': 'function',
                  'function': {'name': 'phone_screen', 'arguments': '{"image":true}'},
                },
            ],
          },
        ),
        for (var i = 1; i <= 3; i++)
          SyntheticCarrier.toolResult(toolCallId: 'call_$i', content: 'frame $i'),
      ];
      final attached = buffer.attachToCarriers(baseCarriers);
      final chatConfig = ChatConfig(systemPrompt: 'sys');

      // Vision model receives only frames 2 & 3 (frame 1 evicted).
      final chatVisionPayload =
          const SdkChatCompletionsAdapter().buildPlannerPayloadFromCarriers(
        carriers: attached,
        config: chatConfig,
        modelName: 'gpt-5.4',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: true),
      );
      final visualUserMsg = (chatVisionPayload['messages'] as List).last as Map;
      expect(visualUserMsg['role'], 'user');
      final urls = (visualUserMsg['content'] as List)
          .whereType<Map>()
          .where((p) => p['type'] == 'image_url')
          .map((p) => (p['image_url'] as Map)['url'] as String)
          .toList();
      expect(urls, ['data:image/jpeg;base64,IMG_2', 'data:image/jpeg;base64,IMG_3']);

      // Text-only DeepSeek omits images completely with zero extra user messages.
      final chatTextOnlyPayload =
          const SdkChatCompletionsAdapter().buildPlannerPayloadFromCarriers(
        carriers: attached,
        config: chatConfig,
        modelName: 'deepseek-v4-pro',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(supportsImageInput: false),
      );
      expect((chatTextOnlyPayload['messages'] as List).last['role'], 'tool');
      expect(chatTextOnlyPayload.toString(), isNot(contains('IMG_2')));
    });

    test(
        'phone_guide tolerates strict-schema zero/empty sentinel optional fields',
        () async {
      final channel = _FakeLabsPhoneChannel();
      addTearDown(channel.dispose);
      final handlers = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 's1',
        runId: 'r1',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );
      final guide =
          handlers.firstWhere((h) => h.definition.name == 'phone_guide');
      final res = await guide.normalizeArguments(
        rawArguments: {
          'screen': 's5',
          'id': 0,
          'target_id': 0,
          'on': <String, dynamic>{},
          'style': 'spotlight',
          'instruction': '请点击领航长页',
          'scroll_hint': '',
          'wait_for_user': false,
          'timeout_ms': 0,
          'annotations': [
            {
              'kind': 'rect',
              'element_id': 15,
              'bounds': <num>[],
              'from': <num>[],
              'to': <num>[],
              'center': <num>[],
              'anchor': <num>[],
              'points': <List<num>>[],
              'radius': 0,
              'direction': '',
              'brush': 'pen',
              'color': 'primary',
              'typography': '',
              'spotlight': true,
              'ttl_ms': 0,
              'label': '领航长页',
            },
          ],
        },
        userMessage: '指引我点击领航长页',
        history: const [],
        now: DateTime(2027, 1, 2),
      );
      expect(res.isValid, isTrue, reason: res.errorSummary);
      expect(res.normalizedArguments['timeout_ms'], isNull);
      expect(res.normalizedArguments['id'], isNull);
      expect(res.normalizedArguments['on'], isNull);
      final anns = res.normalizedArguments['annotations'] as List;
      expect(anns, hasLength(1));
      final ann = anns.single as Map<String, dynamic>;
      expect(ann['kind'], 'rect');
      expect(ann['element_id'], 15);
      expect(ann.containsKey('radius'), isFalse);
      expect(ann.containsKey('ttl_ms'), isFalse);
      expect(ann.containsKey('bounds'), isFalse);
    });
  });
}
