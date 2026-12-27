import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/inline_components/inline_document.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

// Observe what the model chooses for one natural question. No tool or
// presentation is required, and no test metadata is sent to the model.
void main() {
  const targets = {
    'HEADLESS_LIVE_PROVIDER_ANTHROPIC': ChatTurnProviderStyle.anthropicMessages,
    'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS':
        ChatTurnProviderStyle.openaiChatCompletions,
  };
  final env = Platform.environment;
  final id = env['HEADLESS_VISUAL_CASE']?.trim() ?? '';
  for (final target in targets.entries) {
    test('live explainer $id (${target.value.name})', () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: target.value,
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
        final dir = await root.createTemp('$id-${target.value.name}-');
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
      void visit(InlineNode node) {
        modes.add('inline:${node.kind.name}');
        node.children.forEach(visit);
      }

      final nodes = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        blockSyntaxes: const [ComponentSyntax()],
      ).parse(answer);
      for (final node in nodes) {
        if (node is! md.Element || node.tag != 'inline-component') {
          modes.add('markdown');
          continue;
        }
        expect(node.attributes['closed'], 'true');
        final component = InlineDocument.parse(node.attributes['source']!);
        expect(component, isNotNull, reason: 'Invalid native component');
        visit(component!.root);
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
        skip: !id.startsWith('explain-') ||
            (env[target.key] ?? '').trim().isEmpty,
        timeout: const Timeout(Duration(minutes: 3)));
  }
}
