@Tags(['unit'])
library;

import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/models/workspace/resolved_workspace.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

const _model = LLMConfig(
  apiKey: 'fixture',
  apiUrl: 'https://example.org/v1',
  model: 'parent-model',
);
const _workspace = ResolvedWorkspace(
  workspaceId: 'proj',
  isDefault: false,
  fileRoot: '/workspaces/proj',
);

void main() {
  group('DelegateReadonlyToolHandler normalization', () {
    test('accepts up to three web_research tasks without workspace paths',
        () async {
      final handler = DelegateReadonlyToolHandler(
        manager: AgentRunManager(),
        maxParallel: () async => 2,
        supportsWebResearch: true,
        runChild: (_, __, ___) async =>
            const ReadOnlySubagentResult(status: 'completed'),
      );

      final res = await handler.normalizeArguments(
        rawArguments: {
          'tasks': [
            {'profile': 'web_research', 'goal': 'Check A'},
            {'profile': 'web_research', 'goal': 'Check B'},
            {'profile': 'web_research', 'goal': 'Check C'},
          ],
        },
        userMessage: 'Compare A, B, and C',
        history: const [],
        now: DateTime.utc(2027, 1, 1),
      );
      expect(res.isValid, isTrue);
      expect((res.normalizedArguments['tasks'] as List), hasLength(3));
    });

    test('rejects web_research when disabled or when workspace paths are passed',
        () async {
      final disabled = DelegateReadonlyToolHandler(
        manager: AgentRunManager(),
        maxParallel: () async => 2,
        supportsWebResearch: false,
        runChild: (_, __, ___) async =>
            const ReadOnlySubagentResult(status: 'completed'),
      );
      final rejectedDisabled = await disabled.normalizeArguments(
        rawArguments: {
          'tasks': [
            {'profile': 'web_research', 'goal': 'Check A'},
          ],
        },
        userMessage: 'Check A',
        history: const [],
        now: DateTime.utc(2027, 1, 1),
      );
      expect(rejectedDisabled.isValid, isFalse);

      final enabled = DelegateReadonlyToolHandler(
        manager: AgentRunManager(),
        maxParallel: () async => 2,
        supportsWebResearch: true,
        runChild: (_, __, ___) async =>
            const ReadOnlySubagentResult(status: 'completed'),
      );
      final rejectedPaths = await enabled.normalizeArguments(
        rawArguments: {
          'tasks': [
            {
              'profile': 'web_research',
              'goal': 'Check A',
              'paths': ['/workspaces/proj/a.txt'],
            },
          ],
        },
        userMessage: 'Check A',
        history: const [],
        now: DateTime.utc(2027, 1, 1),
      );
      expect(rejectedPaths.isValid, isFalse);
    });
  });

  group('DelegateReadonlyToolHandler multi-stage execution limits', () {
    test('allows two batches up to 4 total tasks and blocks a third batch',
        () async {
      final manager = AgentRunManager(maxConcurrentRuns: 2);
      final handler = DelegateReadonlyToolHandler(
        manager: manager,
        maxParallel: () async => 2,
        supportsWebResearch: true,
        runChild: (_, __, task) async => ReadOnlySubagentResult(
          status: 'completed',
          goal: task.goal,
          profile: task.profile,
          answer: 'Done: ${task.goal}',
          webSources: const [
            ReadOnlySubagentWebSource(
              url: 'https://docs.example.com/a',
              title: 'Docs A',
            ),
          ],
          usedSideModel: true,
        ),
      );

      late ToolResult firstBatch;
      late ToolResult secondBatch;
      late ToolResult thirdBatch;

      final run = manager.start(
        groupId: 7,
        execute: (owner) async {
          owner.bindTurn(42);
          ToolExecutionContext ctx(List<ChatEvent> priorEvents, int taskCount) {
            return ToolExecutionContext(
              groupId: 7,
              toolName: DelegateReadonlyToolHandler.name,
              arguments: {
                'tasks': [
                  for (var i = 0; i < taskCount; i++)
                    {
                      'profile': 'web_research',
                      'goal': 'Research branch $i',
                      'context': '',
                      'paths': const <String>[],
                    },
                ],
              },
              history: const [],
              currentTurnEvents: priorEvents,
              now: DateTime.utc(2027, 1, 1),
              workspace: _workspace,
              localAgentExecution: (
                run: owner,
                turnId: 42,
                model: _model,
                locale: PromptLocale.english,
              ),
            );
          }

          firstBatch = await handler.execute(ctx(const [], 2));
          final batch1Event = ChatEvent(
            turnId: 42,
            groupId: 7,
            sequence: 1,
            eventType: ChatEventType.toolResult,
            payloadJson: {
              'toolName': DelegateReadonlyToolHandler.name,
              'status': 'success',
              'data': firstBatch.data,
            },
          );
          secondBatch = await handler.execute(ctx([batch1Event], 2));
          final batch2Event = ChatEvent(
            turnId: 42,
            groupId: 7,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            payloadJson: {
              'toolName': DelegateReadonlyToolHandler.name,
              'status': 'success',
              'data': secondBatch.data,
            },
          );
          thirdBatch = await handler.execute(ctx([batch1Event, batch2Event], 1));
          return AgentRunOutcome.completed;
        },
      )!;
      await run.done;

      expect(firstBatch.status, ToolExecutionStatus.success);
      expect(firstBatch.data['batchIndex'], 1);
      expect(firstBatch.data['webSourceCount'], 2);

      expect(secondBatch.status, ToolExecutionStatus.success);
      expect(secondBatch.data['batchIndex'], 2);

      expect(thirdBatch.status, ToolExecutionStatus.failure);
      expect(thirdBatch.errorMessage, 'subagent_turn_limit');
    });
  });
}
