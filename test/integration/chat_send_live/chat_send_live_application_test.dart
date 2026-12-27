import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

const _create = 'create_application';
const _guide = 'create_application__guideline';

// Each run sends only the natural prompt to a fresh group. No injected
// selection hints, automatic answers, approvals or follow-up messages.
void main() {
  const targets = {
    'HEADLESS_LIVE_PROVIDER_ANTHROPIC': ChatTurnProviderStyle.anthropicMessages,
    'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS':
        ChatTurnProviderStyle.openaiChatCompletions,
    'HEADLESS_LIVE_PROVIDER_RESPONSES': ChatTurnProviderStyle.openaiResponses,
  };
  final env = Platform.environment;
  final id = env['HEADLESS_APPLICATION_CASE']?.trim() ?? '';
  for (final target in targets.entries) {
    test('live application $id (${target.value.name})', () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: target.value,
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
      for (final result in saved) {
        final path = result.data['sourcePath'] as String;
        final source = await harness.readWorkspaceFile(path.substring(1));
        expect(source.trim(), isNotEmpty);
        expect(result.data, isNot(contains('source')));
        stdout.writeln(
            'Application saved modules=${result.data['uses']} bytes=${result.data['bytes']}');
      }
    },
        tags: const ['live-headless-agent'],
        skip: id.isEmpty || (env[target.key] ?? '').trim().isEmpty,
        timeout: const Timeout(Duration(minutes: 4)));
  }
}
