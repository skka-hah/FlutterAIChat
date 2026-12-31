import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import '../../test_utils/local_test_provider_selector.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

void main() {
  final style = isHeadlessLiveEnabled(ChatTurnProviderStyle.anthropicMessages)
      ? ChatTurnProviderStyle.anthropicMessages
      : ChatTurnProviderStyle.openaiChatCompletions;
  final enabled =
      Platform.environment['HEADLESS_LIVE_INLINE_COMPONENTS'] == '1' &&
          isHeadlessLiveEnabled(style);
  const cases = {
    'inline-stores': ['BarChart'],
    'inline-weather': ['Slider'],
    'inline-budget': ['Slider', 'Segmented', 'Progress'],
  };
  for (final entry in cases.entries) {
    for (var trial = 1; trial <= 2; trial++) {
      test('live native Answer UI ${entry.key} attempt $trial', () async {
        final harness = await ChatSendLiveTestHarness.bootstrap(
            providerStyle: style, enableArtifacts: true);
        addTearDown(harness.dispose);
        final library = await AssetDebugTestCaseLoader().load();
        final item = library.allCases.singleWhere((c) => c.id == entry.key);
        await harness.sendUserMessage(item.prompt);
        final state = await harness.snapshotState();
        expectNoPlannerRequestFailure(state);
        expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
        final answer = state.events
            .lastWhere((e) => e.eventType == ChatEventType.finalAnswer)
            .content!;
        if (Platform.environment['HEADLESS_VISUAL_EXPORT'] == '1') {
          final root =
              await Directory('build/inline-check').create(recursive: true);
          final run = await root.createTemp('${entry.key}-$trial-');
          await File('${run.path}/answer.txt').writeAsString(answer);
        }
        expect(
            state.events
                .where((e) => e.eventType == ChatEventType.assistantToolCall),
            isEmpty,
            reason:
                'These self-contained questions should render in one response.');
        const parser = UiStreamingParser();
        final evaluator = UiEvaluator(catalog: standardAnswerUiCatalog);
        final nodes =
            md.Document(blockSyntaxes: [AnswerUiFenceSyntax()]).parse(answer);
        final kinds = <String>[];
        void visit(UiResolvedNode node) {
          if (node is UiResolvedElement) {
            kinds.add(node.typeName);
            node.children.forEach(visit);
          }
        }

        for (final node in nodes
            .whereType<md.Element>()
            .where((n) => n.tag == 'answer-ui')) {
          expect(node.attributes['closed'], 'true');
          final program = parser.parse(node.attributes['source']!);
          final uiState = evaluator.evaluateInitialStates(program);
          final tree = evaluator.evaluate(program, state: uiState);
          expect(tree.root, isNotNull);
          visit(tree.root!);
        }
        expect(kinds, containsAll(entry.value));
      },
          tags: const ['live-headless-agent'],
          skip: !enabled,
          timeout: const Timeout(Duration(minutes: 3)));
    }
  }
}
