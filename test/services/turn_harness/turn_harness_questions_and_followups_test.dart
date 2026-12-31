import 'dart:io';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:flutter_test/flutter_test.dart';


import 'turn_harness_test_support.dart';

void main() {
  group('TurnHarness', () {
    test('explicit skills enter the transcript once before their accepted inputs',
        () async {
      final root = await Directory.systemTemp.createTemp('turn-skill-fixture-');
      addTearDown(() => root.delete(recursive: true));
      final storage = SkillStorageService(rootDirectoryProvider: () async => root);
      final parser = ExplicitSkillInvocationParser(
        skillRuntimeService: SkillRuntimeService(storageService: storage),
      );
      for (final id in ['review', 'compare']) {
        final directory = await storage.skillDirectory(id);
        await directory.create();
        await File('${directory.path}/SKILL.md').writeAsString(
          '---\nname: $id\ndescription: Workflow $id\n---\nInstructions for $id.',
        );
      }
      final parsed = await parser.parse('/review Check the proposed changes');
      final seededSkill = parsed.invokedSkill!;
      final followUps = FollowUpDispatchQueue();
      followUps.enqueue(
        groupId: 1,
        request: const SendMessageRequest(
          text: '/review Look for gaps',
          additionalStartMessages: [SendMessageRequest(
            text: '/compare\nCompare with the baseline\nCall out tradeoffs.',
          )],
        ),
      );
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final id = await turnRepository.createTurn(ChatTurn(
        id: 1,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: parsed.cleanedUserText,
        providerStateJson: {
          'runtime_context': {
            'seeded_user_messages': [{
              'text': parsed.cleanedUserText,
              'kind': 'start',
              'messageId': 6,
              InvokedSkillContext.explicitEventKey: seededSkill.toJson(),
            }],
          },
        },
      ));
      final planner = RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'The review is complete.',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_review'},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: eventRepository),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: NoopChatStorage(),
        followUpDispatchQueue: followUps,
        explicitSkillParser: parser,
      );
      await harness.runTurn(
        turn: (await turnRepository.getTurn(id))!,
        config: ChatConfig(systemPrompt: ''),
      ).drain<void>();

      final inputs = eventRepository.events.where(
        (event) => event.eventType == ChatEventType.userMessage,
      ).toList();
      expect(inputs.map((event) => event.content), [
        contains('Instructions for review.'),
        'Check the proposed changes',
        'Look for gaps',
        contains('Instructions for compare.'),
        'Compare with the baseline\nCall out tradeoffs.',
      ]);
      expect(inputs.first.payloadJson?['sourceMessageId'], 6);
      expect(inputs.first.payloadJson?[InvokedSkillContext.explicitEventKey],
          containsPair('skillId', 'review'));
      expect(inputs[3].payloadJson?[InvokedSkillContext.explicitEventKey],
          containsPair('skillId', 'compare'));
      expect(inputs[1].payloadJson?['skillReadReceipt'], {
        'skillId': 'review',
        'name': 'review',
        'qualifiedPath': '/skills/installed/review',
      });
      expect(inputs[2].payloadJson?['skillReadReceipt'], isNull);
      expect(inputs[4].payloadJson?['skillReadReceipt'], {
        'skillId': 'compare',
        'name': 'compare',
        'qualifiedPath': '/skills/installed/compare',
      });
      expect(planner.capturedPlannerMessages.single?.map((message) => message.text),
          containsAllInOrder(inputs.map((event) => event.content)));
    });

    test('planner boundary drains steer follow-up as additional start input',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final followUpQueue = FollowUpDispatchQueue();
      final planner = RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '收到补充输入。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_follow_up_start'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '第一问',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      followUpQueue.enqueue(
        groupId: 1,
        request: const SendMessageRequest(
          text: '补充一条',
          dispatchMode: SendMessageDispatchMode.steer,
        ),
      );
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: NoopChatStorage(),
        followUpDispatchQueue: followUpQueue,
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final userEvents = emitted
          .where((event) => event.eventType == ChatEventType.userMessage)
          .toList(growable: false);
      expect(userEvents.map((event) => event.content), ['第一问', '补充一条']);
      expect(
        userEvents.map((event) => event.userMessageKind?.name),
        ['start', 'start'],
      );
      expect(userEvents.first.payloadJson?['dispatchMode'], isNull);
      expect(userEvents.last.payloadJson?['dispatchMode'], 'steer');
      expect(
        planner.capturedPlannerMessages.single
            ?.where((message) => message.role == MessageRole.user)
            .map((message) => message.text)
            .toList(),
        ['第一问', '补充一条'],
      );
    });

    test('steer follow-up becomes follow_up after a non-user event exists',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final followUpQueue = FollowUpDispatchQueue();
      final planner = QueueingDecisionPlannerService(
        queue: followUpQueue,
        queueAfterCall: 1,
        queuedRequest: const SendMessageRequest(
          text: '请顺着刚才的中断继续',
          dispatchMode: SendMessageDispatchMode.steer,
        ),
        decisions: [
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'web_search',
                arguments: {'query': 'OpenAI latest'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_tool_round',
            providerState: {'response_id': 'resp_tool_round'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '继续完成上一轮。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_after_follow_up'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ],
      );
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '第一问',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: FakeDecisionToolCallExecutor(),
        chatStorage: NoopChatStorage(),
        followUpDispatchQueue: followUpQueue,
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final userEvents = emitted
          .where((event) => event.eventType == ChatEventType.userMessage)
          .toList(growable: false);
      expect(userEvents.map((event) => event.content), [
        '第一问',
        '请顺着刚才的中断继续',
      ]);
      expect(
        userEvents.map((event) => event.userMessageKind?.name),
        ['start', 'followUp'],
      );
      expect(userEvents.first.payloadJson?['dispatchMode'], isNull);
      expect(userEvents.last.payloadJson?['dispatchMode'], 'steer');
      expect(planner.planCalls, 2);
      expect(
        planner.capturedPlannerMessages.last
            ?.where((message) => message.role == MessageRole.user)
            .map((message) => message.text)
            .toList(),
        ['第一问', '请顺着刚才的中断继续'],
      );
    });


    test('grouped questions survive a read failure and resume once per call',
        () async {
      final events = InMemoryChatEventRepository();
      final turns = InMemoryChatTurnRepository();
      final steps = InMemoryChatTurnStepRepository();
      final id = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '整理两份文档',
      ));
      ModelToolCall ask(String name, int index) => ModelToolCall(
            providerCallId: name,
            toolName: 'ask_user_question',
            arguments: {
              'questions': [
                {'id': 'format', 'question': '如何整理$name？'},
              ],
            },
            sequence: index,
          );
      final tools = FakeToolCallService(
        executeResult: const ToolPreparationResult(
          toolResult: ToolResult(
            toolName: 'Read',
            status: ToolExecutionStatus.failure,
            errorMessage: 'missing_file',
          ),
        ),
      );
      TurnHarness harness(ModelTurnDecision decision) => TurnHarness(
            plannerService: NativeDecisionPlannerService([decision]),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: AlwaysStopVerifier(),
            toolCallService: tools,
            limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
            chatStorage: NoopChatStorage(),
          );
      final initial = harness(ModelTurnDecision(
        toolCalls: [
          ask('first', 0),
          const ModelToolCall(
            providerCallId: 'lookup',
            toolName: 'Read',
            arguments: {'file_path': 'a.txt'},
            sequence: 1,
          ),
          ask('second', 2),
          const ModelToolCall(
            providerCallId: 'write',
            toolName: 'Write',
            arguments: {'file_path': 'b.txt'},
            sequence: 3,
          ),
          const ModelToolCall(
            providerCallId: 'dependent',
            toolName: 'Read',
            arguments: {'file_path': 'b.txt'},
            sequence: 4,
          ),
        ],
        assistantMessage: null,
        providerState: const {'response_id': 'r1'},
        isTerminal: false,
      ));
      final config = ChatConfig(systemPrompt: '');
      final emitted = await initial
          .runTurn(turn: (await turns.getTurn(id))!, config: config)
          .toList();
      expect(tools.executeInvocationCount, 1);
      expect((await turns.getTurn(id))!.status,
          ChatTurnStatus.awaitingUserInteraction);
      final prompt = AskUserQuestionRequest.fromJson(emitted
          .singleWhere((e) =>
              e.eventType == ChatEventType.assistantQuestionPrompt)
          .payloadJson!);
      expect(prompt.questions.map((q) => q.question),
          ['如何整理first？', '如何整理second？']);
      expect(prompt.questions.map((q) => q.id).toSet(), hasLength(2));
      final first = prompt.questions.first.id;
      final second = prompt.questions.last.id;
      final resumed = harness(const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: '完成',
        providerState: {},
        isTerminal: true,
      ));
      Future<List<ChatEvent>> answer(AskUserQuestionResponse response) =>
          resumed.resumeAfterQuestionAnswered(
            turnId: id,
            request: prompt,
            response: response,
            config: config,
          ).toList();
      expect(
          await answer(AskUserQuestionResponse(
              answersByQuestionId: {first: 'PDF'})),
          isEmpty);
      final sibling = (await steps.listSteps(id))
          .singleWhere((step) => step.providerCallId == 'second');
      expect(
          await resumed.resumeAfterQuestionAnswered(
            turnId: id,
            request: AskUserQuestionRequest.fromJson({
              'agentTurnId': id,
              'stepId': sibling.id,
              'providerCallId': sibling.providerCallId,
              'questions': sibling.toolArgsJson['questions'],
            }),
            response: const AskUserQuestionResponse(
              answersByQuestionId: {'format': 'Markdown'},
            ),
            config: config,
          ).toList(),
          isEmpty);
      expect((await turns.getTurn(id))!.status,
          ChatTurnStatus.awaitingUserInteraction);
      final response = AskUserQuestionResponse(
        answersByQuestionId: {first: 'PDF', second: 'Markdown'},
        selectedOptionLabelsByQuestionId: {
          first: ['PDF'],
          second: ['Other'],
        },
        freeTextAnswersByQuestionId: {second: 'Markdown'},
      );
      final completed = await answer(response);
      expect(completed.last.eventType, ChatEventType.finalAnswer);
      expect(await answer(response), isEmpty);
      expect(tools.executeInvocationCount, 1);
      final ledger = await steps.listSteps(id);
      expect(ledger.map((s) => s.providerCallId),
          ['lookup', 'first', 'second', 'write', 'dependent']);
      expect(ledger.map((s) => s.status), [
        ChatTurnStepStatus.failed,
        ChatTurnStepStatus.completed,
        ChatTurnStepStatus.completed,
        ChatTurnStepStatus.skipped,
        ChatTurnStepStatus.skipped,
      ]);
      expect(ledger[1].resultJson?['answersByQuestionId'], {'format': 'PDF'});
      expect(ledger[1].resultJson?['freeTextAnswersByQuestionId'], isEmpty);
      expect(ledger[2].resultJson?['freeTextAnswersByQuestionId'],
          {'format': 'Markdown'});
      expect(ledger[2].resultJson?['selectedOptionLabelsByQuestionId'],
          {'format': ['Other']});
      final receipts = [...emitted, ...completed].where((e) =>
          e.eventType == ChatEventType.userInteractionResult ||
          e.eventType == ChatEventType.toolError);
      expect(receipts.map((e) => e.payloadJson?['providerCallId']),
          ['lookup', 'first', 'second', 'write', 'dependent']);
    });

    test(
        'suspends turn for ask user question and emits assistant question prompt',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 42,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我设计存储方案',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                providerCallId: 'call_ask_1',
                toolName: 'ask_user_question',
                arguments: {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [
                        {
                          'label': 'SQLite',
                          'description': 'Local relational store',
                        },
                      ],
                    },
                  ],
                },
                sequence: 1,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_ask_1'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
          definitionsByName: const {
            'ask_user_question': ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              runtimeKind: ToolRuntimeKind.userInteraction,
            ),
          },
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        contains(ChatEventType.assistantQuestionPrompt),
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.awaitingUserInteraction,
      );
      final step = (await stepRepository.listSteps(turnId)).single;
      expect(step.providerCallId, 'call_ask_1');
      expect(step.providerResponseId, 'resp_ask_1');
    });

    test(
        'resumeAfterQuestionAnswered records interaction result, completes step, and continues loop',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 43,
          groupId: 1,
          status: ChatTurnStatus.awaitingUserInteraction,
          userInput: '帮我设计存储方案',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          providerStateJson: const {'response_id': 'resp_ask_1'},
        ),
      );
      await stepRepository.createStep(
        ChatTurnStep(
          id: 9,
          turnId: turnId,
          stepIndex: 1,
          providerResponseId: 'resp_ask_1',
          providerCallId: 'call_ask_1',
          toolName: 'ask_user_question',
          toolArgsJson: const {
            'questions': [
              {
                'id': 'storage_layer',
                'header': 'Storage',
                'question': 'Which storage layer should we use?',
                'multiSelect': false,
                'options': [
                  {
                    'label': 'SQLite',
                    'description': 'Local relational store',
                  },
                ],
              },
            ],
          },
          status: ChatTurnStepStatus.planned,
        ),
      );

      final toolCallService = FakeToolCallService(
        executeResult: const ToolPreparationResult.noTool(),
      );
      final harness = TurnHarness(
        plannerService: NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '建议先用 SQLite。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_ask_2'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterQuestionAnswered(
            turnId: turnId,
            request: AskUserQuestionRequest.fromJson(const {
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
              'agentTurnId': 43,
              'stepId': 9,
              'providerCallId': 'call_ask_1',
            }),
            response: AskUserQuestionResponse.fromJson(const {
              'answersByQuestionId': {
                'storage_layer': 'SQLite',
              },
              'selectedOptionLabelsByQuestionId': {
                'storage_layer': ['SQLite'],
              },
              'freeTextAnswersByQuestionId': {},
            }),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(toolCallService.executeInvocationCount, 0);
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userInteractionResult,
          ChatEventType.finalAnswer,
        ]),
      );
      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '建议先用 SQLite。');
      final step = (await stepRepository.getStep(9))!;
      expect(step.status, ChatTurnStepStatus.completed);
      expect(step.providerCallId, 'call_ask_1');
      expect(
        step.resultJson?['answersByQuestionId'],
        containsPair('storage_layer', 'SQLite'),
      );
      expect(
        step.resultJson?['transcriptContent'],
        'User answered AskUserQuestion:\n- Storage: SQLite',
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });


    test(
        'integrates ask-user resume with planner continuation items and final response',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
      final llm = AssertingQuestionLoopPlannerLLM();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 62,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我确定存储方案',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: await createToolPolicyService(),
          availableTools: const [
            ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              descriptionForModel: '当需要用户补充关键决策时使用。',
              runtimeKind: ToolRuntimeKind.userInteraction,
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'questions': ToolArgumentProperty(
                    type: 'array',
                    description: '问题列表',
                  ),
                },
                required: ['questions'],
              ),
            ),
          ],
        ),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
          definitionsByName: const {
            'ask_user_question': ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              runtimeKind: ToolRuntimeKind.userInteraction,
            ),
          },
        ),
        sessionContextService: SessionContextService(
          chatTurnRepository: turnRepository,
          chatEventRepository: eventRepository,
          snapshotRepository: SessionContextSnapshotRepository(
            NoopChatStorage(),
          ),
          chatStorage: NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: testTokenBudgetService(
            maxContextTokens: 10000,
            reservedOutputTokens: 1000,
            safetyMarginTokens: 500,
          ),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: llm),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: NoopChatStorage(),
      );

      final suspended = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(llm.planCalls, 1);
      expect(
        suspended.map((event) => event.eventType),
        contains(ChatEventType.assistantQuestionPrompt),
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.awaitingUserInteraction,
      );

      final step = (await stepRepository.listSteps(turnId)).single;
      final resumed = await harness
          .resumeAfterQuestionAnswered(
            turnId: turnId,
            request: AskUserQuestionRequest.fromJson({
              'questions': const [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
              'agentTurnId': turnId,
              'stepId': step.id,
              'providerCallId': 'ask_call_1',
            }),
            response: AskUserQuestionResponse.fromJson(const {
              'answersByQuestionId': {
                'storage_layer': 'SQLite',
              },
              'selectedOptionLabelsByQuestionId': {
                'storage_layer': ['SQLite'],
              },
              'freeTextAnswersByQuestionId': {},
            }),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(llm.planCalls, 2);
      expect(
        resumed.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userInteractionResult,
          ChatEventType.finalAnswer,
        ]),
      );
      expect(
        resumed
            .lastWhere((event) => event.eventType == ChatEventType.finalAnswer)
            .content,
        '建议采用 SQLite 作为当前方案。',
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
      expect(
        (await turnRepository.getTurn(turnId))!.providerStateJson,
        equals(const {'response_id': 'resp_ask_2'}),
      );
      expect((await stepRepository.getStep(step.id!))!.status,
          ChatTurnStepStatus.completed);
    });

  });
}
