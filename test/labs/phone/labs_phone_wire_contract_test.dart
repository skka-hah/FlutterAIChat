import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_tool_handlers.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

class _CapturingLabsPhoneChannel implements LabsPhoneChannel {
  final List<({String tool, Map<String, dynamic> arguments})> capturedCalls =
      <({String tool, Map<String, dynamic> arguments})>[];

  @override
  Future<LabsPhoneStatus> getStatus() async =>
      const LabsPhoneStatus(supported: true, enabled: true);

  @override
  Future<LabsPhoneStatus> setEnabled(bool enabled) async =>
      LabsPhoneStatus(supported: true, enabled: enabled);

  @override
  Future<LabsPhoneStatus> setMode(LabsPhoneMode mode) async =>
      LabsPhoneStatus(supported: true, enabled: true, mode: mode);

  @override
  Future<LabsPhoneStatus> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async =>
      LabsPhoneStatus(
        supported: true,
        enabled: true,
        guideStyle: guideStyle ?? LabsGuideStyle.highlight,
        ttsEnabled: ttsEnabled ?? false,
        autoReturnAfterQuery: autoReturnAfterQuery ?? false,
      );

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
  ) async =>
      LabsPhonePolicyUpdateResult(
        ok: true,
        status: LabsPhoneStatus(supported: true, enabled: true, policies: policies),
      );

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
    capturedCalls.add((tool: tool, arguments: arguments));
    return const LabsPhoneToolResponse(ok: true, text: 'ok');
  }

  @override
  Future<bool> endRun({
    required String sessionId,
    required String runId,
    bool cancelled = false,
  }) async =>
      true;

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

void main() {
  final fixtureFile = File('test/labs/phone/fixtures/phone_wire_contract.json');
  final fixtureJson =
      jsonDecode(fixtureFile.readAsStringSync()) as Map<String, dynamic>;
  final cases = (fixtureJson['cases'] as List<dynamic>)
      .cast<Map<String, dynamic>>();

  group('L2 Dart wire contract (phone_wire_contract.json)', () {
    test('fixture covers all 13 Labs Android OS Co-Pilot tools', () {
      expect(fixtureJson['schemaVersion'], 1);
      final coveredTools = cases.map((c) => c['tool'] as String).toSet();
      expect(coveredTools, containsAll(labsPhoneToolNames));
    });

    for (final testCase in cases) {
      final id = testCase['id'] as String;
      final toolName = testCase['tool'] as String;
      final inputArgs = Map<String, dynamic>.from(
        testCase['inputArgs'] as Map<String, dynamic>,
      );
      final expectedWireArgs = Map<String, dynamic>.from(
        testCase['expectedWireArgs'] as Map<String, dynamic>,
      );

      test('case $id ($toolName) normalizes and dispatches exact wire payload',
          () async {
        final channel = _CapturingLabsPhoneChannel();
        final handlers = buildLabsPhoneToolHandlers(
          channel: channel,
          sessionId: 'group_wire_1',
          runId: 'run_wire_1',
          ownerActive: () => true,
          ownerCancellation: Completer<void>().future,
        );
        final byName = <String, ToolHandler>{
          for (final h in handlers) h.definition.name: h,
        };
        final handler = byName[toolName];
        expect(handler, isNotNull, reason: 'Missing handler for $toolName');

        final resolution = await handler!.normalizeArguments(
          rawArguments: inputArgs,
          userMessage: 'wire contract case $id',
          history: const [],
          now: DateTime.utc(2027, 1, 2),
        );
        expect(
          resolution.isValid,
          isTrue,
          reason:
              'Expected valid normalization for $id, got ${resolution.errorCode}: ${resolution.errorSummary}',
        );
        expect(resolution.normalizedArguments, equals(expectedWireArgs));

        final result = await handler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: toolName,
            arguments: resolution.normalizedArguments,
            history: const [],
            now: DateTime.utc(2027, 1, 2),
            callId: 'call_$id',
          ),
        );
        expect(result.status, ToolExecutionStatus.success);
        expect(channel.capturedCalls, hasLength(1));
        expect(channel.capturedCalls.single.tool, equals(toolName));
        expect(
          channel.capturedCalls.single.arguments,
          equals(expectedWireArgs),
        );
      });
    }

    test('phone_guide schema advertises canonical List coordinates', () {
      final channel = _CapturingLabsPhoneChannel();
      final guideHandler = buildLabsPhoneToolHandlers(
        channel: channel,
        sessionId: 'group_wire_schema',
        runId: 'run_wire_schema',
        ownerActive: () => true,
        ownerCancellation: Completer<void>().future,
      ).firstWhere((h) => h.definition.name == 'phone_guide');

      final schema = guideHandler.definition.toPlannerJsonSchema();
      final props = schema['properties'] as Map<String, dynamic>;
      expect(props['target_id'], isA<Map<String, dynamic>>());

      final annotationsSchema = props['annotations'] as Map<String, dynamic>;
      final itemProps =
          (annotationsSchema['items'] as Map<String, dynamic>)['properties']
              as Map<String, dynamic>;
      expect((itemProps['bounds'] as Map)['type'], 'array');
      expect((itemProps['center'] as Map)['type'], 'array');
      expect((itemProps['from'] as Map)['type'], 'array');
      expect((itemProps['to'] as Map)['type'], 'array');
      expect((itemProps['anchor'] as Map)['type'], 'array');
      expect((itemProps['points'] as Map)['type'], 'array');
      expect((itemProps['closed'] as Map)['type'], 'boolean');
      expect((itemProps['direction'] as Map)['type'], 'string');
      expect((itemProps['scroll_target_keywords'] as Map)['type'], 'array');
    });
  });
}
