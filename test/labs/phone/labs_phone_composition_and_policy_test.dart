import 'dart:async';

import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_providers.dart';
import 'package:ai_chat/labs/phone/labs_phone_tool_handlers.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CompositionFakeChannel implements LabsPhoneChannel {
  _CompositionFakeChannel({required this.status});

  LabsPhoneStatus status;
  final List<({String sessionId, String runId, bool cancelled})> endedRuns = [];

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
      const [];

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
  }) async =>
      const LabsPhoneToolResponse(ok: true, text: 'ok');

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
  Stream<Map<String, dynamic>> events() => const Stream.empty();
}

void main() {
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
      expect(standard.read(productRuntimeContextProvider), isNull);
    });

    test(
        'Labs registers all 13 phone tools only when enabled and forwards endRun cancelled flag',
        () async {
      final channel = _CompositionFakeChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: false,
          a11yState: LabsA11yState.disabled,
        ),
      );

      final labs = ProviderContainer(
        overrides: [
          ...labsOverrides(),
          labsPhoneChannelProvider.overrideWithValue(channel),
        ],
      );
      addTearDown(labs.dispose);

      await labs.read(labsPhoneStatusProvider.notifier).refresh();
      final factory = labs.read(productToolHandlersProvider)!;

      expect(
        factory(
          groupId: 1,
          sessionId: 'group_1',
          runId: 'run_1',
          ownerActive: () => true,
          ownerCancellation: Completer<void>().future,
        ),
        isEmpty,
      );

      final runtimeContextProvider = labs.read(productRuntimeContextProvider)!;
      expect(await runtimeContextProvider(1), isEmpty);

      await labs.read(labsPhoneStatusProvider.notifier).setEnabled(true);
      await labs
          .read(labsPhoneStatusProvider.notifier)
          .setMode(LabsPhoneMode.guide);
      final enabledSections = await runtimeContextProvider(1);
      expect(enabledSections, hasLength(1));
      expect(enabledSections.single, contains('# phoneCoPilot'));
      expect(enabledSections.single, contains('Active mode: guide'));
      expect(enabledSections.single, contains('phone_guide'));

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

      final cleanup = labs.read(productTurnCleanupProvider)!;
      await cleanup(sessionId: 'group_1', runId: 'run_3');
      await cleanup(sessionId: 'group_1', runId: 'run_4', cancelled: true);
      expect(channel.endedRuns, [
        (sessionId: 'group_1', runId: 'run_3', cancelled: false),
        (sessionId: 'group_1', runId: 'run_4', cancelled: true),
      ]);
    });

    test(
        'MethodChannelLabsPhoneChannel degrades safely on non-Android or MissingPluginException',
        () async {
      final nonAndroid = MethodChannelLabsPhoneChannel(
        isSupportedPlatform: false,
      );
      expect((await nonAndroid.getStatus()).supported, isFalse);
      expect(
        await nonAndroid.openSettings(LabsPhoneSettingsTarget.overlay),
        isFalse,
      );
      expect(
        (await nonAndroid.executeTool(
          tool: 'phone_screen',
          arguments: const {},
          sessionId: 's',
          runId: 'r',
          callId: 'c',
        ))
            .ok,
        isFalse,
      );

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
