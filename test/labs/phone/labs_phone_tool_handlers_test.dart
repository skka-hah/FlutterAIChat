import 'dart:async';

import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_providers.dart';
import 'package:ai_chat/labs/phone/labs_phone_tool_handlers.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLabsPhoneChannel implements LabsPhoneChannel {
  _FakeLabsPhoneChannel({
    LabsPhoneStatus? initialStatus,
    this.nextToolResponse,
  }) : status = initialStatus ?? const LabsPhoneStatus(enabled: true);

  LabsPhoneStatus status;
  LabsPhoneToolResponse? nextToolResponse;
  Completer<LabsPhoneToolResponse>? pendingExecuteCompleter;
  final List<Map<String, dynamic>> toolCalls = <Map<String, dynamic>>[];
  final List<({String sessionId, String runId})> endedRuns =
      <({String sessionId, String runId})>[];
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
  }) async {
    endedRuns.add((sessionId: sessionId, runId: runId));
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
    test('exposes all 11 fixed tools with valid descriptions and schemas', () {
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
      expect(handlers, hasLength(11));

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
      expect(channel.endedRuns, [(sessionId: 'group_8', runId: 'run_cancel')]);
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
  });

  group('ToolPolicyService phone_* handling', () {
    test('auto-runs phone_* tools while still respecting blockedTools',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null,
      );
      final policy = ToolPolicyService(repository: repository);
      await policy.saveExecutionMode(ToolExecutionMode.conservative);

      const tapTool = ToolDefinition(
        name: 'phone_tap',
        title: '点击屏幕元素',
        requiresConfirmation: true,
      );

      final autoAccess = await policy.resolveToolAccess(tapTool);
      expect(autoAccess.executionDecision, ToolPolicyDecision.autoRun);
      expect(autoAccess.isVisibleToPlanner, isTrue);

      await policy.blockTool('phone_tap');
      final blockedAccess = await policy.resolveToolAccess(tapTool);
      expect(blockedAccess.executionDecision, ToolPolicyDecision.blocked);
      expect(blockedAccess.isVisibleToPlanner, isFalse);
    });
  });

  group('Product composition isolation (Standard vs Labs)', () {
    test('Standard container has zero phone_* tool handlers and cleanup hooks',
        () {
      final standard = ProviderContainer();
      addTearDown(standard.dispose);

      expect(standard.read(productToolHandlersProvider), isNull);
      expect(standard.read(productTurnCleanupProvider), isNull);
    });

    test('Labs registers all 11 phone tools only when enabled and runs endRun cleanup',
        () async {
      final channel = _FakeLabsPhoneChannel(
        initialStatus: const LabsPhoneStatus(
          supported: true,
          enabled: false,
          a11yState: LabsA11yState.disabled,
        ),
      );
      addTearDown(channel.dispose);

      final labs = ProviderContainer(
        overrides: [
          ...labsOverrides(),
          labsPhoneChannelProvider.overrideWithValue(channel),
        ],
      );
      addTearDown(labs.dispose);

      await labs.read(labsPhoneStatusProvider.notifier).refresh();
      final factory = labs.read(productToolHandlersProvider)!;

      // Disabled => 0 handlers (no wasted prompt tokens).
      final whenDisabled = factory(
        groupId: 1,
        sessionId: 'group_1',
        runId: 'run_1',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );
      expect(whenDisabled, isEmpty);

      // Enabled (even with missing permissions) => all 11 static handlers.
      await labs.read(labsPhoneStatusProvider.notifier).setEnabled(true);
      final whenEnabledMissingPerms = factory(
        groupId: 1,
        sessionId: 'group_1',
        runId: 'run_2',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );
      expect(
        whenEnabledMissingPerms.map((h) => h.definition.name).toList(),
        equals(labsPhoneToolNames),
      );

      // Turning on permissions keeps all 11 tool JSON schemas byte-for-byte identical.
      channel.status = channel.status.copyWith(
        a11yState: LabsA11yState.connected,
        overlayGranted: true,
      );
      await labs.read(labsPhoneStatusProvider.notifier).refresh();
      final whenEnabledReady = factory(
        groupId: 1,
        sessionId: 'group_1',
        runId: 'run_3',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      );
      for (var i = 0; i < labsPhoneToolNames.length; i++) {
        expect(
          whenEnabledReady[i].definition.toPlannerJsonSchema(),
          equals(whenEnabledMissingPerms[i].definition.toPlannerJsonSchema()),
        );
      }

      // Cleanup calls channel.endRun with sessionId/runId.
      final cleanup = labs.read(productTurnCleanupProvider)!;
      await cleanup(sessionId: 'group_1', runId: 'run_3');
      expect(channel.endedRuns, [(sessionId: 'group_1', runId: 'run_3')]);
    });

    test('MethodChannelLabsPhoneChannel degrades safely on non-Android or MissingPluginException',
        () async {
      final nonAndroid = MethodChannelLabsPhoneChannel(
        isSupportedPlatform: false,
      );
      expect((await nonAndroid.getStatus()).supported, isFalse);
      expect(await nonAndroid.openSettings(LabsPhoneSettingsTarget.overlay),
          isFalse);
      expect((await nonAndroid.executeTool(
        tool: 'phone_screen',
        arguments: const {},
        sessionId: 's',
        runId: 'r',
        callId: 'c',
      )).ok, isFalse);

      // MissingPluginException when platform is flagged supported without handler.
      TestWidgetsFlutterBinding.ensureInitialized();
      final missingPlugin = MethodChannelLabsPhoneChannel(
        methodChannel: const MethodChannel('ai_chat/test_missing_labs_phone'),
        eventChannel: const EventChannel('ai_chat/test_missing_labs_events'),
        isSupportedPlatform: true,
      );
      expect((await missingPlugin.getStatus()).supported, isFalse);
      expect(await missingPlugin.stopActiveTask(), isFalse);
      expect(await missingPlugin.endRun(sessionId: 's', runId: 'r'), isFalse);
    });
  });
}
