import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import '../../test_utils/local_test_provider_selector.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

// Observe what the model chooses for one natural question. No tool or
// presentation is required, and no test metadata is sent to the model.
void main() {
  final env = Platform.environment;
  final id = env['HEADLESS_VISUAL_CASE']?.trim() ?? '';
  for (final style in const [
    ChatTurnProviderStyle.anthropicMessages,
    ChatTurnProviderStyle.openaiChatCompletions,
  ]) {
    test('live explainer $id (${style.name})', () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        enableArtifacts: true,
      );
      addTearDown(harness.dispose);
      final library = await AssetDebugTestCaseLoader().load();
      final item = library.allCases.singleWhere(
        (c) => c.id == id && c.tags.contains('explainer'),
      );
      final prior = (await harness.listTurns()).map((t) => t.id).toSet();
      await harness.sendUserMessage(item.prompt);
      final state = (await harness.autoContinueCurrentTurn()).finalState;
      expectNoPlannerRequestFailure(state);
      expectTurnState(state, expectedStatus: ChatTurnStatus.completed);
      expectEventTypes(state, includes: const [ChatEventType.finalAnswer]);
      final answer = state.events
          .lastWhere((e) => e.eventType == ChatEventType.finalAnswer)
          .content!;

      // Compaction can put the final answer in a continuation turn. Collect
      // successful saves across this send and read each file after any edits.
      final ledger = ChatEventRepository(harness.databaseHelper);
      final events = <ChatEvent>[];
      for (final turn in state.turns.where((t) => !prior.contains(t.id))) {
        events.addAll(await ledger.listEventsByTurn(turn.id!));
      }
      final visuals = <String, String>{};
      for (final event in events) {
        if (event.eventType != ChatEventType.toolResult ||
            event.payloadJson?['toolName'] != 'create_visualization') {
          continue;
        }
        final result = ToolResult.fromJson(event.payloadJson!);
        if (result.status != ToolExecutionStatus.success) continue;
        final path = result.data['sourcePath'] as String;
        expect(path, startsWith('/workspaces/'));
        final type = result.data['type'] as String;
        expect(type, isIn(['html', 'svg']));
        visuals[path] = type;
      }
      if (env['HEADLESS_VISUAL_EXPORT'] == '1') {
        final root =
            await Directory('build/visual-debug').create(recursive: true);
        final dir = await root.createTemp('$id-${style.name}-');
        await File('${dir.path}/answer.md').writeAsString(answer);
        var index = 0;
        for (final visual in visuals.entries) {
          final source =
              await harness.readWorkspaceFile(visual.key.substring(1));
          final stem = ++index == 1 ? 'visual' : 'visual-$index';
          await File('${dir.path}/$stem.${visual.value}').writeAsString(source);
        }
        stdout.writeln('Explainer saved to ${dir.path}');
      }

      final modes = <String>{};
      void visit(UiResolvedNode node) {
        if (node is UiResolvedElement) {
          modes.add('ui:${node.typeName}');
          node.children.forEach(visit);
        }
      }

      const uiParser = UiStreamingParser();
      final uiEvaluator = UiEvaluator(catalog: standardAnswerUiCatalog);
      final nodes = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        blockSyntaxes: [AnswerUiFenceSyntax()],
      ).parse(answer);
      for (final node in nodes) {
        if (node is! md.Element || node.tag != 'answer-ui') {
          modes.add('markdown');
          continue;
        }
        expect(node.attributes['closed'], 'true');
        final program = uiParser.parse(node.attributes['source']!);
        final state = uiEvaluator.evaluateInitialStates(program);
        final tree = uiEvaluator.evaluate(program, state: state);
        expect(tree.root, isNotNull, reason: 'Invalid native Answer UI block');
        visit(tree.root!);
      }
      modes.addAll(visuals.values.map((type) => 'artifact:$type'));
      stdout.writeln('Explainer $id modes=${modes.join(',')}');
      expect(modes, isNotEmpty);
      expect(
          events.map((e) => e.eventType), contains(ChatEventType.userMessage));
      expect(events.map((e) => e.eventType),
          isNot(contains(ChatEventType.toolError)));
    },
        tags: const ['live-headless-agent'],
        skip: !id.startsWith('explain-') || !isHeadlessLiveEnabled(style),
        timeout: const Timeout(Duration(minutes: 3)));
  }
}
