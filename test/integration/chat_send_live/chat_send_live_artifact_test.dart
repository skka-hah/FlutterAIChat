import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

// The prompts live in assets/debug/test_cases.json. These are test expectations,
// never routing hints or fixture data injected into the conversation.
const _interactiveCases = {
  'artifact-mobile-radius',
  'artifact-mobile-seesaw',
  'artifact-mobile-parabola',
};
void main() {
  const targets = {
    'HEADLESS_LIVE_PROVIDER_ANTHROPIC': ChatTurnProviderStyle.anthropicMessages,
    'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS':
        ChatTurnProviderStyle.openaiChatCompletions,
    'HEADLESS_LIVE_PROVIDER_RESPONSES': ChatTurnProviderStyle.openaiResponses,
  };
  final caseId =
      Platform.environment['HEADLESS_VISUAL_CASE'] ?? 'artifact-mobile-radius';
  for (final target in targets.entries) {
    test('live visual $caseId (${target.value.name})', () async {
      if (!_interactiveCases.contains(caseId)) {
        fail('Select a supported visual case with HEADLESS_VISUAL_CASE.');
      }
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: target.value,
        enableArtifacts: true,
      );
      addTearDown(harness.dispose);
      final cases = await AssetDebugTestCaseLoader().load();
      final example = cases.allCases.singleWhere((c) => c.id == caseId);
      final priorTurnIds =
          (await harness.snapshotState()).turns.map((t) => t.id).toSet();
      await harness.sendUserMessage(example.prompt);
      final state = (await harness.autoContinueCurrentTurn()).finalState;
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expectEventTypes(state, includes: const [ChatEventType.finalAnswer]);

      // Auto-compaction may start a continuation after the tool has saved
      // the visual. Only look at turns created by this single user send.
      final ledger = ChatEventRepository(harness.databaseHelper);
      final events = <ChatEvent>[];
      for (final turn
          in state.turns.where((t) => !priorTurnIds.contains(t.id))) {
        events.addAll(await ledger.listEventsByTurn(turn.id!));
      }
      final source = await _savedInteractiveSource(harness, events);
      if (Platform.environment['HEADLESS_VISUAL_EXPORT'] == '1') {
        // Only the final visual goes to disk, never a trace or provider payload.
        final root =
            await Directory('build/visual-debug').create(recursive: true);
        final run = await root.createTemp('$caseId-${target.value.name}-');
        final path = '${run.path}/visual.html';
        await File(path).writeAsString(source);
        stdout.writeln('Visual sample saved to $path');
      }
    },
        tags: const ['live-headless-agent'],
        skip: (Platform.environment[target.key] ?? '').isEmpty);
  }
}

Future<String> _savedInteractiveSource(
  ChatSendLiveTestHarness harness,
  List<ChatEvent> events,
) async {
  final createIndex = events.indexWhere((event) =>
      event.eventType == ChatEventType.assistantToolCall &&
      event.payloadJson?['toolName'] == 'create_visualization');
  expect(createIndex, isNonNegative, reason: 'Expected an artifact request.');
  final guideIndex = events.lastIndexWhere(
      (event) =>
          event.eventType == ChatEventType.toolResult &&
          event.payloadJson?['toolName'] == 'create_visualization__guideline',
      createIndex);
  expect(guideIndex, isNonNegative,
      reason: 'Expected a completed guideline before generation.');
  final guide = ToolResult.fromJson(events[guideIndex].payloadJson!);
  expect(guide.status, ToolExecutionStatus.success);
  expect(const ToolResultContextProjector().projectToContextText(guide),
      contains('vertical swipes'));

  // The executor can finish two calls sequentially from one planner decision.
  // Only a new assistant snapshot shows a second decision after the guideline.
  expect(
      events.getRange(guideIndex + 1, createIndex).any(
          (event) => event.eventType == ChatEventType.assistantTurnSnapshot),
      isTrue,
      reason:
          'The first create_visualization must be a new decision after the guideline result.');
  final saved = events.skip(createIndex + 1).lastWhere(
      (event) =>
          event.eventType == ChatEventType.toolResult &&
          event.payloadJson?['toolName'] == 'create_visualization',
      orElse: () =>
          throw TestFailure('Expected an artifact saved by the tool.'));
  final result = ToolResult.fromJson(saved.payloadJson!);
  expect(result.status, ToolExecutionStatus.success);
  expect(result.data['type'], 'html');
  expect(result.data['warnings'], isEmpty);
  final path = result.data['sourcePath'] as String;
  expect(path, startsWith('/workspaces/'));
  final source = await harness.readWorkspaceFile(path.substring(1));
  expect(source, contains('--app-artifact-'));
  expect(source, contains('<script'));
  // The interaction can live directly on a figure, including an SVG or canvas.
  expect(
      source,
      matches(RegExp(
        r'<(?:input|button|select)\b|(?:on|addEventListener\(\s*["\x27])(?:click|pointer|touch|input|change|mouse)',
        caseSensitive: false,
      )));
  return source;
}
