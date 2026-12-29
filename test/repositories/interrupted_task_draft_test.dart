import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_item.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late DatabaseHelper storage;
  late ChatTurnRepository turns;
  late ChatEventRepository events;
  late int group;
  final image = ChatAttachment.image(
    localId: 'map',
    fileName: 'map.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
    localPath: '/workspaces/trip/map.png',
  );

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    storage = DatabaseHelper(
        databaseName: 'task-draft-${DateTime.now().microsecondsSinceEpoch}.db');
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    group = await storage.insertGroup(ChatGroup(title: 'Review'));
    turns = ChatTurnRepository(storage);
    events = ChatEventRepository(storage);
  });

  Future<int> start({int? parent, int? owner, String request = '安排周末行程'}) =>
      turns.createTurn(ChatTurn(
        groupId: owner ?? group,
        status: ChatTurnStatus.running,
        userInput: request,
        providerStateJson: parent == null
            ? null
            : {
                'runtime_context': {
                  ActiveTurnCompactionApplyResult.updatesKey: {
                    'turnId': parent,
                    'entries': ['not a second source'],
                  },
                },
              },
      ));

  Future<void> answer(int id) async {
    final request = AskUserQuestionRequest(
      agentTurnId: id,
      providerCallId: 'private-call',
      questions: const [
        AskUserQuestionItem(
            id: 'q1',
            header: '交通',
            question: '怎么出行？',
            multiSelect: false,
            options: []),
        AskUserQuestionItem(
            id: 'q2',
            header: '行程',
            question: '还有什么要求？',
            multiSelect: false,
            options: []),
      ],
    );
    await events.appendAssistantQuestionPrompt(
      turnId: id,
      groupId: group,
      request: request,
      content: '未选项',
    );
    const response = AskUserQuestionResponse(
        answersByQuestionId: {'q1': '坐火车', 'q2': '下午出发'});
    await events.appendUserInteractionResult(
      turnId: id,
      groupId: group,
      response: response,
      content: 'User answered AskUserQuestion:\n- 交通: 坐火车\n- 行程: 下午出发',
      payloadJson: {...response.toJson(), 'providerCallId': 'private-call'},
    );
  }

  Future<void> step(int id, String tool, ChatTurnStepStatus status,
      {Map<String, dynamic>? data}) async {
    await storage.insertTurnStep(ChatTurnStep(
      turnId: id,
      stepIndex: (await storage.getTurnSteps(id)).length,
      toolName: tool,
      toolArgsJson: const {'input': 'private arguments'},
      status: status,
      resultJson: data,
    ));
  }

  test(
      'only accepted user inputs and answers survive in order, without authorizations or side effects',
      () async {
    final id = await start();
    await events.appendUserMessage(
        turnId: id, groupId: group, content: '安排周末行程');
    await events.appendUserMessage(turnId: id, groupId: group, content: '预算五百');
    await events.appendUserMessage(
        turnId: id,
        groupId: group,
        content: 'private system',
        kind: ChatEventUserMessageKind.systemReminder);
    await answer(id);
    await events.appendUserMessage(
        turnId: id,
        groupId: group,
        content: '改成上午',
        kind: ChatEventUserMessageKind.followUp);
    await events.appendToolResult(
        turnId: id, groupId: group, content: 'private result');
    await events.appendToolConfirmation(
        turnId: id,
        groupId: group,
        toolName: 'Delete',
        arguments: const {'file_path': '/private'},
        summary: 'private authorization');
    await step(id, 'ask_user_question', ChatTurnStepStatus.completed, data: {
      'answersByQuestionId': {'q1': '坐火车'}
    });
    await step(id, 'Delete', ChatTurnStepStatus.planned);
    await turns.interruptAbandonedTurns();

    final draft = (await turns.continuationDraft(group, id))!;
    expect(draft.text,
        matches(RegExp('安排周末行程.*预算五百.*交通.*坐火车.*下午出发.*改成上午', dotAll: true)));
    expect('坐火车'.allMatches(draft.text), hasLength(1));
    for (final excluded in ['private', '未选项', 'Delete', 'ask_user_question']) {
      expect(draft.text, isNot(contains(excluded)));
    }
    expect((await turns.getTurn(id))!.status, ChatTurnStatus.cancelled);
    expect(await turns.getTurnsByGroup(group), hasLength(1));
    expect(await storage.getTurnSteps(id), hasLength(2));
  });

  test(
      'multiple compactions retain old attachments, corrections and uncertain actions exactly once',
      () async {
    final first = await start();
    await events.appendUserMessage(
        turnId: first, groupId: group, content: '安排周末行程', attachments: [image]);
    await answer(first);
    await step(first, 'Write', ChatTurnStepStatus.completed, data: {
      'filePath': '/workspaces/trip/plan.md',
      'content': 'private body'
    });
    await turns.markCompleted(first, stopReason: 'auto_compacted_continue');
    final middle = await start(parent: first);
    final notes = ChatAttachment(
      localId: 'notes',
      kind: ChatAttachmentKind.document,
      source: ChatAttachmentSource.localFile,
      fileName: 'notes.txt',
      mimeType: 'text/plain',
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: const {
        'text': 'private document',
        'truncated': true
      },
    );
    await events.appendUserMessage(
        turnId: middle,
        groupId: group,
        content: '改成上午',
        attachments: [notes],
        kind: ChatEventUserMessageKind.followUp);
    await step(middle, 'create_calendar_event', ChatTurnStepStatus.failed,
        data: {'outcome': 'unconfirmed'});
    await turns.markCompleted(middle, stopReason: 'auto_compacted_continue');
    final last = await start(parent: middle);
    await events.appendUserMessage(
        turnId: last,
        groupId: group,
        content: '最终改到中午',
        extraPayloadJson: const {'dispatchMode': 'steer'},
        attachments: [image]);
    await step(last, 'Edit', ChatTurnStepStatus.running);
    await turns.interruptAbandonedTurns();
    final draft = (await turns.continuationDraft(group, last))!;
    for (final expected in [
      '安排周末行程',
      '坐火车',
      '改成上午',
      '最终改到中午',
      'Write',
      '/workspaces/trip/plan.md'
    ]) {
      expect(expected.allMatches(draft.text), hasLength(1), reason: expected);
    }
    expect(draft.text, contains('未能确认结果的步骤为 create_calendar_event、Edit'));
    expect(draft.text, contains('请先向我确认'));
    expect(draft.text, isNot(contains('private')));
    expect(draft.text, isNot(contains('not a second source')));
    expect(draft.attachments.map((a) => a.localId), ['map', 'notes']);
    expect(draft.attachments.last.documentText, 'private document');
    expect(draft.attachments.last.documentTruncated, isTrue);
  });

  test(
      'status-only waits are editable interruptions, user cancellations stay closed',
      () async {
    final id = await start();
    await turns.markAwaitingUserInteraction(id);
    final cancelled = await start(request: 'A different request');
    await turns.markCancelled(cancelled, stopReason: 'cancelled_by_user');

    expect(await turns.interruptAbandonedTurns(), isEmpty);
    expect((await turns.getTurn(id))?.stopReason, 'app_process_interrupted');
    expect((await turns.continuationDraft(group, id))?.text,
        '请继续上次中断的任务。\n安排周末行程');
    expect(await turns.continuationDraft(group, cancelled), isNull);
  });

  test('same request text never links independent tasks or other groups',
      () async {
    final other = await storage.insertGroup(ChatGroup(title: 'Other'));
    for (final owner in [group, other]) {
      final id = await start(owner: owner);
      await events.appendUserMessage(
          turnId: id, groupId: owner, content: 'private', attachments: [image]);
      await turns.markCompleted(id, stopReason: 'auto_compacted_continue');
      final next = await start(parent: owner == group ? null : id);
      await events.appendUserMessage(
          turnId: next,
          groupId: group,
          content: '下午出发',
          extraPayloadJson: const {'dispatchMode': 'steer'});
      await turns.markCancelled(next, stopReason: 'app_process_interrupted');
      final draft = (await turns.continuationDraft(group, next))!;
      expect(draft.text, contains('安排周末行程'));
      expect(draft.text, contains('下午出发'));
      expect(draft.text, isNot(contains('private')));
      expect(draft.attachments, isEmpty);
      expect(await turns.continuationDraft(other, next), isNull);
    }
  });

  test(
      'real compaction links its source even with no accepted changes and no next decision',
      () async {
    final original = ChatTurn(
      groupId: group,
      status: ChatTurnStatus.running,
      userInput: 'x' * 12000,
      providerStateJson: {
        'runtime_context': {
          'user_attachments': [image.toJson()]
        }
      },
    );
    final id = await turns.createTurn(original);
    final harness = TurnHarness(
      plannerService: _UnusedPlanner(),
      turnRepository: turns,
      eventRepository: events,
      transcriptBuilderService:
          TranscriptBuilderService(eventRepository: events),
      turnVerifier: TurnVerifier(),
      toolCallService: _UnusedTools(),
      chatStorage: storage,
      sessionContextService: SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: events,
        snapshotRepository: SessionContextSnapshotRepository(storage),
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: SessionTokenBudgetService(),
        summaryService: SessionSummaryService(
            summaryGenerator: (_) async => '<summary>private digest</summary>'),
        chatService: ChatService(llm: _BudgetModel()),
      ),
    );
    await harness
        .runTurn(
            turn: original.copyWith(id: id),
            config: ChatConfig(systemPrompt: ''))
        .firstWhere(
            (event) => event.eventType == ChatEventType.contextCompacted);
    final next = (await turns.getTurnsByGroup(group)).last.id!;
    expect(next, isNot(id));
    await turns.interruptAbandonedTurns();
    final draft = (await turns.continuationDraft(group, next))!;
    expect(draft.attachments.map((a) => a.localId), ['map']);
    expect(original.userInput.allMatches(draft.text), hasLength(1));
    expect(draft.text, isNot(contains('private digest')));
  });
}

class _UnusedPlanner extends Fake implements AgentPlannerService {}

class _UnusedTools extends Fake implements ToolCallService {}

class _BudgetModel extends Fake implements BaseLLM {
  @override
  String getModelName(ChatConfig config) => 'recovery-test';
}
