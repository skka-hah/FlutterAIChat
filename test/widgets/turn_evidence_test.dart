import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LLM extends Fake implements BaseLLM {}

class _Harness extends Fake implements TurnHarness {
  late Stream<ChatEvent> Function(ChatTurn turn, ChatConfig config) events;

  @override
  Stream<ChatEvent> runTurn(
          {required ChatTurn turn, required ChatConfig config}) =>
      events(turn, config);
}

void main() {
  late ProviderContainer scope;
  late WebChatStorage storage;
  late ChatEventRepository events;
  late ChatTurnRepository turns;
  late _Harness harness;
  late int group;
  final resume = find.byTooltip('准备继续上次任务');

  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    storage = WebChatStorage(prefs);
    events = ChatEventRepository(storage);
    turns = ChatTurnRepository(storage);
    harness = _Harness();
    group = await storage.insertGroup(ChatGroup(title: '计划'));
    scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(prefs),
      // No automatic title request in this test.
      chatSendCoordinatorProvider.overrideWith(DefaultChatSendCoordinator.new),
      appSettingsRepositoryProvider.overrideWithValue(
          AppSettingsRepository(prefs, localDefaultsLoader: () async => null)),
      chatServiceProvider.overrideWithValue(ChatService(llm: _LLM())),
      turnHarnessFactoryProvider.overrideWithValue((_) => harness),
      voiceInputControllerProvider.overrideWithValue(null),
    ]);
    scope.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(group);
    scope.read(hasMoreMessagesProvider.notifier).state = false;
    scope.read(isInitializingProvider.notifier).state = false;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ChatMessageList()),
        )));
  }

  Future<List<ChatMessage>> send(WidgetTester tester) async {
    var done = false;
    final pending = scope
        .read(chatSendCoordinatorProvider)
        .sendMessage(
          '安排周末行程',
          scheduleAutoSummary: () {},
          cancelActiveStream: () {},
        )
        .whenComplete(() => done = true);
    // Advance both the widget clock and the asynchronous stream completion.
    for (var i = 0; i < 12 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(done, isTrue, reason: 'Send did not finish');
    await pending;
    await tester.pumpAndSettle();
    return storage.getMessagesByGroup(group);
  }

  Future<ChatEvent> steer(int id) => events.appendUserMessage(
        groupId: group,
        turnId: id,
        content: '改成上午',
        kind: ChatEventUserMessageKind.followUp,
        extraPayloadJson: const {'dispatchMode': 'steer'},
      );

  Future<ChatEvent> failure(int id) => events.appendFinalAnswer(
        groupId: group,
        turnId: id,
        content: '请求失败',
        payloadJson: const {'messageStatus': 'failed'},
      );

  testWidgets('a page read before a steer stays attached to the same answer',
      (tester) async {
    await open(tester);
    harness.events = (turn, config) async* {
      final id = turn.id!;
      // A foreign event must not attach evidence to this group's answer.
      yield ChatEvent(
        turnId: id,
        groupId: group + 1,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        content: '外部结果',
        payloadJson: const {
          'toolName': 'fetch_webpage',
          'status': 'success',
          'data': {
            'url': 'https://foreign.example',
            'processedContent': 'foreign'
          },
        },
      );
      yield await events.appendToolResult(
          groupId: group,
          turnId: id,
          content: '已读取',
          payloadJson: const {
            'toolName': 'fetch_webpage',
            'status': 'success',
            'data': {
              'url': 'https://museum.example/times',
              'title': '开放时间',
              'processedContent': '周末上午开放',
            },
          });
      yield await steer(id);
      yield await events.appendFinalAnswer(
          groupId: group,
          turnId: id,
          content: '上午可以参观，[见安排](https://museum.example/times)。');
      await turns.markCompleted(id);
    };
    final rows = await send(tester);
    final result =
        rows.singleWhere((m) => m.contentType == MessageContentType.toolResult);
    final amendment = rows.lastWhere((m) => m.isUser);
    final id = rows.last.payloadJson!['agentTurnId'];
    expect(result.payloadJson?['agentTurnId'], id);
    expect(amendment.payloadJson?['agentTurnId'], id);
    expect(amendment.payloadJson?['dispatchMode'], 'steer');
    scope.read(selectedMessagesNotifierProvider).setMessages([
      result.copyWith(id: 44, payloadJson: {
        ...result.payloadJson!,
        'agentTurnId': 44,
        'data': const {
          'url': 'https://unrelated.example',
          'processedContent': 'other'
        },
      }),
      ...rows,
    ]);
    await tester.pumpAndSettle();
    expect(find.text('改成上午'), findsOneWidget);
    await tester.tap(find.byTooltip('查看来源（1 个）'));
    await tester.pumpAndSettle();
    expect(find.text('开放时间'), findsOneWidget);
    expect(find.text('已读并引用'), findsOneWidget);
  });

  for (final mode in ['补充', '附件', '答复', '已完成', '未确认', '压缩', '异常', '普通失败']) {
    testWidgets('failed send offers real continuation progress — $mode',
        (tester) async {
      await open(tester);
      harness.events = (turn, config) async* {
        var id = turn.id!;
        yield await events.appendUserMessage(
            turnId: id, groupId: group, content: turn.userInput);
        if (mode == '补充' || mode == '异常') yield await steer(id);
        if (mode == '附件') {
          yield await events.appendUserMessage(
            groupId: group,
            turnId: id,
            content: '',
            kind: ChatEventUserMessageKind.followUp,
            extraPayloadJson: const {'dispatchMode': 'steer'},
            attachments: [
              ChatAttachment(
                localId: 'notes',
                kind: ChatAttachmentKind.document,
                source: ChatAttachmentSource.localFile,
                fileName: 'notes.txt',
                mimeType: 'text/plain',
                status: ChatAttachmentStatus.ready,
                providerFileRefJson: const {'text': 'secret'},
              )
            ],
          );
        }
        if (mode == '答复') {
          yield await events.appendUserInteractionResult(
            groupId: group,
            turnId: id,
            content: '火车',
            response: const AskUserQuestionResponse(
              answersByQuestionId: {'transport': '火车'},
            ),
          );
        }
        if (mode == '未确认' || mode == '压缩') {
          await storage.insertTurnStep(ChatTurnStep(
            turnId: id,
            stepIndex: 1,
            toolName: 'create_calendar_event',
            toolArgsJson: const {'private': 'secret'},
            status: ChatTurnStepStatus.failed,
            resultJson: const {'outcome': 'unconfirmed'},
          ));
        }
        if (mode == '已完成') {
          await storage.insertTurnStep(ChatTurnStep(
            turnId: id,
            stepIndex: 1,
            toolName: 'Write',
            toolArgsJson: const {'input': 'secret'},
            status: ChatTurnStepStatus.completed,
            resultJson: const {'filePath': '/workspaces/trip/plan.md'},
          ));
        }
        if (mode == '压缩') {
          await turns.markCompleted(id, stopReason: 'auto_compacted_continue');
          final next = await turns.createTurn(ChatTurn(
              groupId: group,
              status: ChatTurnStatus.running,
              userInput: turn.userInput,
              providerStateJson: {
                'runtime_context': {
                  'compacted_user_updates': {'turnId': id}
                }
              }));
          config.run!.bindContinuation(previousTurnId: id, turnId: next);
          id = next;
        }
        if (mode == '异常') throw StateError('offline');
        if (mode != '未确认') yield await failure(id);
        if (mode == '补充') {
          // A failure bubble can precede persistence of the terminal turn.
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        await turns.markFailed(id, errorMessage: 'max_iterations_reached');
      };
      final rows = await send(tester);
      final terminal = rows.last;
      final task = (await storage.getTurnsByGroup(group)).last;
      expect(terminal.status, MessageStatus.failed);
      expect(terminal.payloadJson?['agentTurnId'], task.id);
      expect(task.status, ChatTurnStatus.failed);
      expect(find.byTooltip('重新编辑问题'), findsOneWidget);
      expect(find.byTooltip('切换模型'), findsOneWidget);
      if (mode == '普通失败') {
        expect(resume, findsNothing);
        return;
      }
      await tester.tap(resume);
      await tester.pumpAndSettle();
      final draft = scope.read(textControllerProvider).text;
      expect(draft, contains('安排周末行程'));
      expect(draft, isNot(contains('secret')));
      if (mode == '附件') {
        expect(scope.read(composerAttachmentsProvider).single.localId, 'notes');
      } else if (mode == '答复') {
        expect(draft, contains('火车'));
      } else if (mode == '补充' || mode == '异常') {
        expect(draft, contains('改成上午'));
      } else if (mode == '已完成') {
        expect(draft, contains('/workspaces/trip/plan.md'));
      } else {
        expect(draft, contains('create_calendar_event'));
        expect(draft, contains('未能确认'));
      }
      expect(await storage.getMessagesByGroup(group), hasLength(rows.length));
    });
  }

  testWidgets('a failed task cannot offer recovery in another group or backend',
      (tester) async {
    await open(tester);
    final original = scope.read(currentGroupProvider)!;
    final id = await turns.createTurn(ChatTurn(
        groupId: group, status: ChatTurnStatus.failed, userInput: '私人请求'));
    await steer(id);
    for (final other in [
      original.copyWith(id: group + 1),
      original.copyWith(backendId: 'remote'),
    ]) {
      scope.read(currentGroupProvider.notifier).state = other;
      scope.read(selectedMessagesNotifierProvider).setMessages([
        ChatMessage(id: 1, text: '当前问题', role: MessageRole.user),
        ChatMessage(
            id: 2,
            text: '失败',
            role: MessageRole.assistant,
            status: MessageStatus.failed,
            payloadJson: {'agentTurnId': id}),
      ]);
      await tester.pumpAndSettle();
      expect(find.byTooltip('重新编辑问题'), findsOneWidget);
      expect(resume, findsNothing);
    }
  });

  testWidgets('a stopped stream that throws stays cancelled', (tester) async {
    await open(tester);
    harness.events = (turn, config) async* {
      yield await steer(turn.id!);
      scope.read(agentRunManagerProvider).cancel(config.run!.runId);
      throw StateError('stream closed');
    };
    final rows = await send(tester);
    final turn = (await storage.getTurnsByGroup(group)).single;
    expect(turn.status, ChatTurnStatus.cancelled);
    expect(turn.stopReason, 'cancelled_by_user');
    expect(rows.last.status, MessageStatus.interrupted);
    expect(resume, findsNothing);
  });
}
