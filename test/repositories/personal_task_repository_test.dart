import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/personal_task.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/repositories/personal_task_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _model = TurnModelBinding(
  providerId: 'provider',
  modelId: 'model',
  style: ApiStyle.responses,
  endpoint: 'endpoint-fingerprint',
  reasoningEffort: 'low',
);
final _runAt = DateTime(2030, 1, 1, 12);
final _expiresAt = _runAt.add(const Duration(minutes: 5));
const _prompt = 'Summarize the request as a brief plan';
const _answer = 'Review the requirements, then validate the outcome.';

void main() {
  late String filename;
  late DatabaseHelper storage;
  late Database db;
  late PersonalTaskRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    filename = 'personal-task-${DateTime.now().microsecondsSinceEpoch}.db';
    storage = DatabaseHelper(databaseName: filename);
    db = await storage.database;
    repository = PersonalTaskRepository(storage);
  });

  tearDown(() async {
    if (db.isOpen) await db.close();
    await databaseFactory
        .deleteDatabase(p.join(await getDatabasesPath(), filename));
  });

  Future<PersonalTask> plan() => repository.plan(
        title: 'Short plan',
        prompt: _prompt,
        model: _model,
        runAt: _runAt,
        expiresAt: _expiresAt,
      );

  test('a version 20 store keeps its conversations and can schedule tasks',
      () async {
    final groupId = await storage.insertGroup(ChatGroup(title: 'Existing'));
    await db.execute('DROP TABLE assistant_task_requests');
    await db.execute('DROP TABLE assistant_tasks');
    await db.execute('DROP TABLE assistant_home');
    await db.execute('DROP TABLE personal_tasks');
    await db.setVersion(20);
    await db.close();

    storage = DatabaseHelper(databaseName: filename);
    db = await storage.database;
    repository = PersonalTaskRepository(storage);

    expect(await db.getVersion(), DatabaseHelper.schemaVersion);
    expect((await storage.getGroupById(groupId))?.title, 'Existing');
    expect(await repository.list(now: _runAt), isEmpty);
    final task = await plan();
    expect((await repository.get(task.id))?.model?.toJson(), _model.toJson());
  });

  test('records the first scheduler acknowledgement for the matching revision',
      () async {
    final task = await plan();
    expect(task.enqueuedAt, isNull);

    final acceptedAt = _runAt.subtract(const Duration(minutes: 1));
    await repository.markEnqueued(task.id, task.revision + 1, acceptedAt);
    expect((await repository.get(task.id))?.enqueuedAt, isNull);

    await repository.markEnqueued(task.id, task.revision, acceptedAt);
    await repository.markEnqueued(task.id, task.revision, _runAt);
    expect((await repository.get(task.id))?.enqueuedAt, acceptedAt);
  });

  test('adds creation identities without modifying a version 21 plan',
      () async {
    final original = await plan();
    await db.execute('DROP TABLE assistant_task_requests');
    await db.execute('DROP TABLE assistant_tasks');
    await db.execute('DROP TABLE assistant_home');
    await db.execute('DROP INDEX idx_personal_tasks_request');
    await db.execute('ALTER TABLE personal_tasks DROP COLUMN request_key');
    await db.execute('ALTER TABLE personal_tasks DROP COLUMN result_turn_id');
    await db.execute('ALTER TABLE personal_tasks DROP COLUMN recurrence');
    await db.setVersion(21);
    await db.close();

    storage = DatabaseHelper(databaseName: filename);
    db = await storage.database;
    repository = PersonalTaskRepository(storage);

    expect((await repository.get(original.id))?.prompt, _prompt);
    final saved = await repository.plan(
      title: 'New plan',
      prompt: _prompt,
      model: _model,
      runAt: _runAt,
      expiresAt: _expiresAt,
      requestId: '2:3',
    );
    expect(saved.id, isNot(original.id));
    expect(await db.getVersion(), DatabaseHelper.schemaVersion);
  });

  test('one chat step persists only one exact task plan', () async {
    Future<PersonalTask> save(String id, String prompt, {bool active = true}) =>
        repository.plan(
          title: 'Short plan',
          prompt: prompt,
          model: _model,
          runAt: _runAt,
          expiresAt: _expiresAt,
          requestId: id,
          canCreate: () => active,
        );
    final plans = await Future.wait([
      save('5:9', _prompt),
      save('5:9', _prompt),
    ]);
    expect(plans[0].id, plans[1].id);
    await expectLater(save('5:9', 'Changed prompt'), throwsStateError);
    await expectLater(save('5:10', _prompt, active: false), throwsStateError);
    expect(await repository.list(now: _runAt), hasLength(1));
  });

  test('admits a single concurrent claim at the start of the execution window',
      () async {
    final task = await plan();
    final before = _runAt.subtract(const Duration(milliseconds: 1));
    expect(await repository.claim(task.id, task.revision, before), isNull);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.planned);

    final claims = await Future.wait([
      repository.claim(task.id, task.revision, _runAt),
      repository.claim(task.id, task.revision, _runAt),
    ]);
    expect(claims.whereType<PersonalTask>().single.status,
        PersonalTaskStatus.running);
    expect(await repository.claim(task.id, task.revision, _expiresAt), isNull);
    expect(await repository.cancel(task.id, task.revision), isFalse);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.running);
  });

  test('ignores stale revisions and expires unclaimed plans at the window end',
      () async {
    final task = await plan();
    final second = await plan();
    final staleRevision = task.revision + 1;
    expect(await repository.claim(task.id, staleRevision, _expiresAt), isNull);
    expect(await repository.cancel(task.id, staleRevision), isFalse);
    expect(await repository.fail(task.id, staleRevision, 'work_interrupted'),
        isFalse);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.planned);

    expect(await repository.claim(task.id, task.revision, _expiresAt), isNull);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.expired);
    expect(
        (await repository.get(second.id))?.status, PersonalTaskStatus.planned);
    final listed = await repository.list(now: _expiresAt);
    expect(listed.map((task) => task.status),
        everyElement(PersonalTaskStatus.expired));
  });

  test('foreground reads see current results and expose expiry without writing',
      () async {
    final task = await plan();
    final worker =
        PersonalTaskRepository(DatabaseHelper(databaseName: filename));
    final waiting = await plan();
    expect(await worker.claim(task.id, task.revision, _runAt), isNotNull);
    expect(
      (await repository.readStatuses(now: _expiresAt))
          .map((task) => task.status),
      [PersonalTaskStatus.running, PersonalTaskStatus.expired],
    );
    expect((await worker.get(waiting.id))?.status, PersonalTaskStatus.planned);
    expect(
      await worker.complete(task.id, task.revision,
          turn: _turn(), events: _events()),
      isTrue,
    );
    final statuses = await repository.readStatuses(now: _expiresAt);
    expect(statuses.first.status, PersonalTaskStatus.completed);
    expect(statuses.first.resultGroupId, isNotNull);
  });

  test('cancelled tasks and interrupted executions cannot publish or rerun',
      () async {
    final cancelled = await plan();
    final interrupted = await plan();
    expect(await repository.cancel(cancelled.id, cancelled.revision), isTrue);
    expect(await repository.claim(cancelled.id, cancelled.revision, _runAt),
        isNull);
    expect(
        await repository.fail(
            interrupted.id, interrupted.revision, 'work_interrupted'),
        isFalse);
    await repository.claim(interrupted.id, interrupted.revision, _runAt);
    expect(
        await repository.fail(
            interrupted.id, interrupted.revision, 'work_interrupted'),
        isTrue);

    expect(await repository.claim(interrupted.id, interrupted.revision, _runAt),
        isNull);
    for (final task in [cancelled, interrupted]) {
      expect(
          await repository.complete(task.id, task.revision,
              turn: _turn(), events: _events()),
          isFalse);
    }
    expect((await repository.get(cancelled.id))?.status,
        PersonalTaskStatus.cancelled);
    final failed = (await repository.get(interrupted.id))!;
    expect(failed.status, PersonalTaskStatus.failed);
    expect(failed.failureCode, 'work_interrupted');
    expect(await storage.getAllGroups(), isEmpty);
  });

  test(
      'persists exactly one conversation with remapped transcript and timeline',
      () async {
    final originalGroup =
        await storage.insertGroup(ChatGroup(title: 'Existing'));
    final originalTurn = await storage.insertTurn(
      ChatTurn(
          groupId: originalGroup,
          status: ChatTurnStatus.completed,
          userInput: 'Existing'),
    );
    final originalMessage = await storage.insertMessage(
      ChatMessage(text: 'Existing', role: MessageRole.user),
      originalGroup,
    );
    final task = await plan();
    await repository.claim(task.id, task.revision, _runAt);
    final turn = _turn(id: originalTurn, groupId: originalGroup);
    final events = _events(turn: turn, messageId: originalMessage);

    expect(
        await repository.complete(task.id, task.revision + 1,
            turn: turn, events: events),
        isFalse);
    expect(
        await repository.fail(task.id, task.revision + 1, 'work_interrupted'),
        isFalse);
    expect(
        await Future.wait([
          repository.complete(task.id, task.revision,
              turn: turn, events: events),
          repository.complete(task.id, task.revision,
              turn: turn, events: events),
        ]),
        unorderedEquals([true, false]));

    final completed = (await repository.get(task.id))!;
    expect(completed.status, PersonalTaskStatus.completed);
    expect(completed.failureCode, isNull);
    final groupId = completed.resultGroupId!;
    expect(groupId, isNot(originalGroup));
    expect(await storage.getAllGroups(), hasLength(2));
    final group = (await storage.getGroupById(groupId))!;
    expect(group.isLocal, isTrue);
    expect(group.title, task.title);

    final savedTurn = (await storage.getTurnsByGroup(groupId)).single;
    final turnId = savedTurn.id!;
    expect(turnId, isNot(originalTurn));
    expect(savedTurn.status, ChatTurnStatus.completed);
    expect(savedTurn.userInput, _prompt);
    expect(savedTurn.finalResponseText, _answer);
    expect(savedTurn.modelName, _model.modelId);
    expect(savedTurn.providerStyle, ChatTurnProviderStyle.openaiResponses);
    final runtime = savedTurn.providerStateJson?['runtime_context'] as Map;
    expect(runtime[TurnModelBinding.key]['primary'], _model.toJson());

    final messages = await storage.getMessagesByGroup(groupId);
    expect(messages.map((message) => message.text), [_prompt, _answer]);
    expect(messages.first.id, isNot(originalMessage));
    expect(messages.first.isUser, isTrue);
    expect(messages.last.isAssistant, isTrue);
    expect(messages.last.payloadJson?['agentTurnId'], turnId);
    expect(messages.last.payloadJson?['isFinalAnswer'], isTrue);

    final savedEvents = await storage.getEventsByTurn(turnId);
    expect(savedEvents.map((event) => event.sequence), [1, 2, 3]);
    expect(savedEvents.map((event) => event.groupId), everyElement(groupId));
    expect(savedEvents.map((event) => event.turnId), everyElement(turnId));
    expect(savedEvents.map((event) => event.id), isNot(contains(901)));
    expect(
        ChatEvent.firstInputMessageId(savedEvents, groupId), messages.first.id);
    expect(savedEvents.last.content, messages.last.text);
    expect(savedEvents[1].payloadJson?['logicalId'], 'finalReasoning:$turnId');
    expect(savedEvents.last.payloadJson?['logicalId'],
        messages.last.payloadJson?['logicalId']);

    await storage.deleteGroup(groupId);
    expect((await repository.get(task.id))?.resultGroupId, isNull);
    expect(
        (await repository.get(task.id))?.status, PersonalTaskStatus.completed);
  });

  test('a failed transcript write rolls back the whole result', () async {
    final task = await plan();
    await repository.claim(task.id, task.revision, _runAt);
    final turn = _turn();
    final events = _events(turn: turn);

    expect(
        await repository.complete(task.id, task.revision,
            turn: turn, events: [events.first, events.first, events.last]),
        isFalse);
    await expectLater(
      repository.complete(task.id, task.revision,
          turn: turn, events: [...events, events[1]]),
      throwsA(isA<DatabaseException>()),
    );
    expect(await storage.getAllGroups(), isEmpty);
    expect((await repository.get(task.id))?.status, PersonalTaskStatus.running);
    expect(
        await repository.fail(task.id, task.revision, 'arbitrary error text'),
        isTrue);
    expect((await repository.get(task.id))?.failureCode, 'execution_failed');
  });

  test('migrates version 25 personal_tasks cleanly with default once recurrence',
      () async {
    final original = await plan();
    await db.execute('ALTER TABLE personal_tasks DROP COLUMN recurrence');
    await db.setVersion(25);
    await db.close();

    storage = DatabaseHelper(databaseName: filename);
    db = await storage.database;
    repository = PersonalTaskRepository(storage);

    expect(await db.getVersion(), DatabaseHelper.schemaVersion);
    final migrated = (await repository.get(original.id))!;
    expect(migrated.recurrence, PersonalTaskRecurrence.once);

    final daily = await repository.plan(
      title: 'Morning briefing',
      prompt: _prompt,
      model: _model,
      runAt: _runAt,
      expiresAt: _expiresAt,
      recurrence: PersonalTaskRecurrence.daily,
    );
    expect((await repository.get(daily.id))?.recurrence,
        PersonalTaskRecurrence.daily);
  });

  test(
      'recurring task completes once per revision and advances cleanly without replay',
      () async {
    final task = await repository.plan(
      title: 'Daily brief',
      prompt: _prompt,
      model: _model,
      runAt: _runAt,
      expiresAt: _expiresAt,
      recurrence: PersonalTaskRecurrence.daily,
    );
    expect(task.recurrence, PersonalTaskRecurrence.daily);

    final claimed = await repository.claim(task.id, task.revision, _runAt);
    expect(claimed?.status, PersonalTaskStatus.running);

    final turn = _turn();
    final events = _events(turn: turn);
    final finishedAt = _runAt.add(const Duration(minutes: 1));
    expect(
      await repository.complete(
        task.id,
        task.revision,
        turn: turn,
        events: events,
        now: finishedAt,
      ),
      isTrue,
    );

    // Revision 1 is superseded and cannot be completed or claimed again.
    expect(
      await repository.complete(
        task.id,
        task.revision,
        turn: turn,
        events: events,
        now: finishedAt,
      ),
      isFalse,
    );
    expect(await repository.claim(task.id, task.revision, finishedAt), isNull);

    final next = (await repository.get(task.id))!;
    expect(next.revision, task.revision + 1);
    expect(next.status, PersonalTaskStatus.planned);
    expect(next.recurrence, PersonalTaskRecurrence.daily);
    expect(next.enqueuedAt, isNull);
    expect(next.runAt, DateTime(2030, 1, 2, 12));
    expect(next.expiresAt, next.runAt.add(const Duration(minutes: 5)));
    expect(next.resultGroupId, isNotNull);
    expect(next.resultTurnId, isNotNull);
    expect(await repository.pendingSchedules(), [(next.id, next.revision)]);

    // Cancelling stops future recurrences permanently.
    expect(await repository.cancel(next.id, next.revision), isTrue);
    final cancelled = (await repository.get(next.id))!;
    expect(cancelled.status, PersonalTaskStatus.cancelled);
    expect(await repository.pendingSchedules(), isEmpty);
    expect(
      await repository.claim(next.id, next.revision, next.runAt),
      isNull,
    );
  });

  test('recurring task advances on transient failure and missed windows',
      () async {
    final task = await repository.plan(
      title: 'Weekday digest',
      prompt: _prompt,
      model: _model,
      runAt: DateTime(2030, 1, 4, 8, 0), // Friday
      expiresAt: DateTime(2030, 1, 4, 8, 30),
      recurrence: PersonalTaskRecurrence.weekdays,
    );
    expect(task.runAt.weekday, DateTime.friday);

    // Transient failure advances to Monday 08:00.
    expect(await repository.claim(task.id, task.revision, task.runAt),
        isNotNull);
    expect(
      await repository.fail(
        task.id,
        task.revision,
        'execution_failed',
        now: DateTime(2030, 1, 4, 8, 5),
      ),
      isTrue,
    );
    final afterFail = (await repository.get(task.id))!;
    expect(afterFail.revision, 2);
    expect(afterFail.status, PersonalTaskStatus.planned);
    expect(afterFail.runAt, DateTime(2030, 1, 7, 8, 0)); // Monday
    expect(afterFail.enqueuedAt, isNull);

    // Offline until Thursday 07:30 -> late claim skips Mon/Tue/Wed and schedules Thu 08:00.
    expect(
      await repository.claim(
        afterFail.id,
        afterFail.revision,
        DateTime(2030, 1, 10, 7, 30),
      ),
      isNull,
    );
    final afterSkip = (await repository.get(task.id))!;
    expect(afterSkip.revision, 3);
    expect(afterSkip.status, PersonalTaskStatus.planned);
    expect(afterSkip.runAt, DateTime(2030, 1, 10, 8, 0)); // Thursday
    expect(afterSkip.enqueuedAt, isNull);
    expect(afterSkip.failureCode, 'window_missed');
    expect(afterSkip.missedLastWindow, isTrue);

    await repository.clearFailureNotice(afterSkip.id, afterSkip.revision);
    expect((await repository.get(task.id))?.failureCode, isNull);

    // list() after expiry also advances without creating multiple catch-up runs
    // and records window_missed for user visibility.
    final listed = await repository.list(now: DateTime(2030, 1, 14, 9, 0));
    expect(listed, hasLength(1));
    expect(listed.single.revision, 4);
    expect(listed.single.status, PersonalTaskStatus.planned);
    expect(listed.single.runAt, DateTime(2030, 1, 15, 8, 0)); // Tuesday
    expect(listed.single.failureCode, 'window_missed');
    expect(await repository.hasActiveSchedules(now: DateTime(2030, 1, 14, 9, 0)),
        isTrue);
  });
}

ChatTurn _turn({int id = 71, int groupId = 72}) => ChatTurn(
      id: id,
      groupId: groupId,
      status: ChatTurnStatus.completed,
      userInput: _prompt,
      finalResponseText: _answer,
      createdAt: _runAt,
      updatedAt: _runAt.add(const Duration(seconds: 1)),
      completedAt: _runAt.add(const Duration(seconds: 1)),
      providerStateJson: {'response_id': 'provider-response'},
    );

List<ChatEvent> _events({ChatTurn? turn, int messageId = 99}) {
  final source = turn ?? _turn();
  return [
    ChatEvent(
      id: 901,
      turnId: source.id!,
      groupId: source.groupId,
      sequence: 1,
      role: MessageRole.user,
      eventType: ChatEventType.userMessage,
      content: _prompt,
      payloadJson: {'userMessageKind': 'start', 'messageId': messageId},
      createdAt: source.createdAt,
    ),
    ChatEvent(
      id: 902,
      turnId: source.id!,
      groupId: source.groupId,
      sequence: 2,
      role: MessageRole.assistant,
      eventType: ChatEventType.assistantReasoningDelta,
      content: 'Consider the expected outcome',
      payloadJson: {'logicalId': 'finalReasoning:${source.id}'},
      createdAt: source.updatedAt,
    ),
    ChatEvent(
      id: 903,
      turnId: source.id!,
      groupId: source.groupId,
      sequence: 3,
      role: MessageRole.assistant,
      eventType: ChatEventType.finalAnswer,
      content: _answer,
      payloadJson: {'isFinalAnswer': true, 'logicalId': 'final:${source.id}'},
      createdAt: source.completedAt,
    ),
  ];
}
