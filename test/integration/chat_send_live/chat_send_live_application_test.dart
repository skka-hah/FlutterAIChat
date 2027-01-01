import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_source_path.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_utils/local_test_provider_selector.dart';
import '../../testing/browser_application_verifier.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

const _create = 'create_application';
const _guide = 'create_application__guideline';

// Each run sends only the natural prompt to a fresh group. No injected
// selection hints, automatic answers, approvals or follow-up messages.
void main() {
  final env = Platform.environment;
  final id = env['HEADLESS_APPLICATION_CASE']?.trim() ?? '';
  for (final style in ChatTurnProviderStyle.values) {
    test('live application $id (${style.name})', () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        enableArtifacts: true,
      );
      addTearDown(harness.dispose);
      final library = await AssetDebugTestCaseLoader().load();
      final item = library.allCases.singleWhere(
        (c) =>
            c.id == id &&
            (c.tags.contains('application') ||
                c.tags.contains('application-control')),
      );
      await harness.sendUserMessage(item.prompt);
      final state = await harness.snapshotState();
      final events = state.events;
      final calls = events
          .where((e) => e.eventType == ChatEventType.assistantToolCall)
          .map((e) => e.payloadJson?['toolName'])
          .toList();
      stdout.writeln(
          'Application probe $id status=${state.latestTurn?.status.name} calls=${calls.join(",")}');
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expectEventTypes(state, includes: const [ChatEventType.finalAnswer]);
      if (item.tags.contains('application-control')) {
        expect(calls, isNot(contains(_create)));
        expect(calls, isNot(contains(_guide)));
        final answer =
            events.lastWhere((e) => e.eventType == ChatEventType.finalAnswer);
        expect(answer.content?.trim(), isNotEmpty);
        return;
      }
      final creation = events.indexWhere((e) =>
          e.eventType == ChatEventType.assistantToolCall &&
          e.payloadJson?['toolName'] == _create);
      expect(creation, isNonNegative,
          reason: 'Expected a reusable application.');
      final guide = events.lastIndexWhere(
          (e) =>
              e.eventType == ChatEventType.toolResult &&
              e.payloadJson?['toolName'] == _guide,
          creation);
      expect(guide, isNonNegative, reason: 'Read the guide before authoring.');
      final carrier = SessionContextService.transcriptCarriers([events[guide]])
          .single as SyntheticCarrier;
      expect(carrier.role, SyntheticRole.toolResult);
      expect(carrier.content, contains('window.artifact'));
      // Two tool calls issued together cannot use each other's results.
      expect(
          events
              .getRange(guide + 1, creation)
              .any((e) => e.eventType == ChatEventType.assistantTurnSnapshot),
          isTrue);
      final saved = events
          .skip(creation + 1)
          .where((e) =>
              e.eventType == ChatEventType.toolResult &&
              e.payloadJson?['toolName'] == _create)
          .map((e) => ToolResult.fromJson(e.payloadJson!))
          .where(TurnDelivery.hasDisplayableResult);
      expect(saved, isNotEmpty, reason: 'Expected a launchable result.');
      final canRunBrowser = resolvePlaywrightPython() != null;
      for (final result in saved) {
        final path = result.data['sourcePath'] as String;
        final source = await harness.readWorkspaceFile(path.substring(1));
        expect(source.trim(), isNotEmpty);
        expect(result.data, isNot(contains('source')));
        final runtime = ApplicationRuntime.fromSaved(result.data['runtime']) ??
            ApplicationRuntime.html;
        final displayMode =
            ApplicationDisplayMode.fromSaved(result.data['display']);
        final modules = ((result.data['uses'] as List?) ?? const [])
            .whereType<String>()
            .toSet();
        final companionFiles = <String, String>{};
        final modulePaths = ((result.data['modulePaths'] as List?) ?? const [])
            .whereType<String>();
        final modulesDir = applicationModulesDirPath(path);
        final modulePrefix = modulesDir == null ? null : '$modulesDir/';
        for (final modulePath in modulePaths) {
          if (modulePrefix != null && modulePath.startsWith(modulePrefix)) {
            final relativeName = modulePath.substring(modulePrefix.length);
            companionFiles[relativeName] =
                await harness.readWorkspaceFile(modulePath.substring(1));
          }
        }
        stdout.writeln(
            'Application saved runtime=${runtime.wireValue} display=${displayMode.wireValue} '
            'modules=${result.data['uses']} companionFiles=${companionFiles.keys.toList()} '
            'bytes=${result.data['bytes']}');

        if (canRunBrowser) {
          final browser = await verifyApplicationInRealBrowser(
            source: source,
            runtime: runtime,
            displayMode: displayMode,
            modules: modules,
            companionFiles: companionFiles,
          );
          stdout.writeln(
              'Browser verify $id ok=${browser.ok} ready=${browser.readyReceived} '
              'threeReady=${browser.threeReady} fallback=${browser.threeFallback} '
              'nonBlank=${browser.nonBlank} buckets=${browser.uniqueColorBuckets} '
              'errors=${browser.runtimeErrors} console=${browser.consoleErrors} '
              'csp=${browser.cspViolations} capsuleOverlaps=${browser.capsuleOverlaps}');
          expect(browser.readyReceived, isTrue,
              reason: 'Generated app never signaled ready in real browser.');
          if (runtime.usesThree) {
            expect(browser.threeReady, isTrue,
                reason: 'Generated Three.js app failed WebGL boot '
                    '(fallback=${browser.threeFallback}).');
            expect(browser.threeFallback, isNull);
          }
          expect(browser.runtimeErrors, isEmpty,
              reason: 'Generated app threw runtime errors: ${browser.runtimeErrors}');
          expect(browser.consoleErrors, isEmpty,
              reason: 'Generated app logged console errors: ${browser.consoleErrors}');
          expect(browser.cspViolations, isEmpty,
              reason: 'Generated app violated offline CSP: ${browser.cspViolations}');
          expect(browser.nonBlank, isTrue,
              reason: 'Generated app rendered a blank screen '
                  '(buckets=${browser.uniqueColorBuckets}, luma=${browser.lumaRange}).');
          expect(browser.capsuleOverlaps, isEmpty,
              reason: 'Generated app overlapped immersive capsule: ${browser.capsuleOverlaps}');
        }
      }
    },
        tags: const ['live-headless-agent'],
        skip: id.isEmpty || !isHeadlessLiveEnabled(style),
        timeout: const Timeout(Duration(minutes: 4)));
  }
}
