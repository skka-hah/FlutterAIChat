import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/interaction/pending_decisions.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_drag_to_collapse.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _form = ChatBackendPendingInteraction(
  reference: ChatBackendInteractionReference(
    backendId: 'dsh',
    executionId: 'run',
    interactionId: 'questions',
    kind: 'question',
    appSessionId: 1,
  ),
  title: '路线',
  prompt: '',
  questions: [
    ChatBackendQuestion(
      id: 'street',
      prompt: '更想沿着哪种街道走？',
      options: [
        ChatBackendQuestionOption(label: '安静的街巷'),
        ChatBackendQuestionOption(label: '有小店的街道'),
      ],
    ),
    ChatBackendQuestion(id: 'time', prompt: '什么时候出发？'),
  ],
);

const _approval = ChatBackendPendingInteraction(
  reference: ChatBackendInteractionReference(
    backendId: 'dsh',
    executionId: 'run',
    interactionId: 'write',
    kind: 'approval',
    appSessionId: 1,
    payload: {'toolName': 'Write'},
  ),
  title: '保存路线',
  prompt: '允许覆盖原有的散步路线吗？',
  actions: ['allow-once', 'reject'],
);

class _Recorder extends Fake implements ChatController {
  final actions = <String>[];
  Completer<void>? response;
  final answers = <Map<String, Object?>>[];

  @override
  Future<void> confirmToolInvocation(ChatMessage message,
      {bool trustTool = false}) async {
    actions.add(trustTool ? 'trust' : 'allow-once');
  }

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {
    actions.add('reject');
  }

  @override
  Future<void> resolveBackendPendingInteraction(
    ChatBackendPendingInteraction interaction, {
    required String action,
    Map<String, Object?> payload = const {},
  }) async {
    actions.add(action);
    answers.add(payload);
    await response?.future;
  }
}

void main() {
  late ProviderContainer container;
  late _Recorder recorder;
  final open = find.byKey(const ValueKey('pending-decision-button'));
  final panel = find.byKey(const ValueKey('pending-decision-panel'));

  setUp(() {
    recorder = _Recorder();
    container = ProviderContainer(overrides: [
      chatControllerProvider.overrideWithValue(recorder),
      chatInteractionCoordinatorProvider.overrideWith((ref) =>
          DefaultChatInteractionCoordinator(ref,
              submitQuestionToBackend: (_, response) async {
            recorder.actions.add('answer');
            recorder.answers.add(response.toJson());
          })),
    ]);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_form, _approval];
  });

  Future<void> mount(
    WidgetTester tester, {
    bool reduce = false,
    bool settle = true,
    double? scale,
    Widget? editor,
  }) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: reduce ? AppTheme.dark() : AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData.fromView(tester.view).copyWith(
              disableAnimations: reduce,
              textScaler: TextScaler.linear(scale ?? (reduce ? 1.4 : 1)),
            ),
            child: Scaffold(
              body: Stack(
                children: [
                  if (editor != null) editor,
                  const Align(
                    alignment: Alignment.bottomRight,
                    child: PendingDecisionButton(),
                  ),
                  const PendingDecisionPanel(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  double panelOffset(WidgetTester tester) =>
      tester.getTopLeft(panel).dy -
      tester.getTopLeft(find.byType(AppDragToCollapse)).dy;

  Future<Offset> answerThenConfirm(WidgetTester tester,
      {bool reduce = false, bool gap = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 780);
    addTearDown(tester.view.reset);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '本地');
    final timeline = container.read(selectedMessagesNotifierProvider);
    timeline.setMessages([
      ChatMessage(
        id: 101,
        text: '请确认安排',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: const {
          'type': 'prompt',
          'agentTurnId': 42,
          'status': 'awaitingResponse',
          'questions': [
            {
              'id': 'when',
              'question': '什么时候出发？',
              'options': [
                {'label': '上午'},
                {'label': '下午'},
              ]
            }
          ]
        },
      ),
    ]);
    await mount(tester, reduce: reduce, scale: 1);
    await tester.tap(find.text('上午'));
    await tester.pumpAndSettle();
    final position = tester.getCenter(find.text('提交并继续'));
    await tester.tapAt(position);
    await tester.pump();
    expect(recorder.actions, ['answer']);
    if (gap) {
      timeline.setMessages([]);
      await tester.pump();
      expect(panel, findsNothing);
    }
    timeline.setMessages([
      ChatMessage(
        id: 102,
        text: '删除清单',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const ToolInvocation(
          toolName: 'Delete',
          arguments: {'file_path': 'docs/plan.md'},
          status: ToolInvocationStatus.awaitingConfirmation,
          requiresConfirmation: true,
          summary: '删除清单',
        ).toJson(),
      ),
    ]);
    await tester.pump();
    await tester.pump();
    return position;
  }

  for (final reduce in [false, true]) {
    for (final gap in [false, true]) {
      testWidgets(
          'answer double tap cannot approve deletion '
          '(reduced: $reduce, gap: $gap)', (tester) async {
        final position =
            await answerThenConfirm(tester, reduce: reduce, gap: gap);
        await tester.pump(Duration(milliseconds: reduce || gap ? 45 : 225));
        final confirm = find.ancestor(
            of: find.text('确认删除'), matching: find.byType(FilledButton));
        expect(tester.getRect(confirm).contains(position), isTrue);
        await tester.tapAt(position);
        await tester.pump();
        expect(recorder.actions, ['answer']);
        await tester.pump(kDoubleTapTimeout);
        await tester.tap(confirm);
        expect(recorder.actions, ['answer', 'allow-once']);
      });
    }
  }

  testWidgets('a nearby refusal still works after an answer', (tester) async {
    await answerThenConfirm(tester, reduce: true);
    await tester.pump(const Duration(milliseconds: 45));
    await tester.tap(find.text('拒绝'));
    expect(recorder.actions, ['answer', 'reject']);
  });

  testWidgets('an explicit keyboard approval bypasses the pointer guard',
      (tester) async {
    await answerThenConfirm(tester, reduce: true);
    Focus.of(tester.element(find.text('确认删除'))).requestFocus();
    await tester.pump(const Duration(milliseconds: 45));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(recorder.actions, ['answer', 'allow-once']);
  });

  testWidgets('an explicit semantics approval bypasses the pointer guard',
      (tester) async {
    await answerThenConfirm(tester, reduce: true);
    await tester.pump(const Duration(milliseconds: 45));
    tester.semantics.tap(find.semantics.byLabel('确认删除'));
    await tester.pump();
    expect(recorder.actions, ['answer', 'allow-once']);
  });

  testWidgets('repeat taps cannot authorize a replacement remote approval',
      (tester) async {
    final pending = container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier);
    pending.state = const [_approval];
    await mount(tester, reduce: true);
    final allow = find.text('仅本次允许');
    await tester.tap(allow);
    expect(recorder.actions, ['allow-once']);
    pending.state = [
      ChatBackendPendingInteraction(
        reference: const ChatBackendInteractionReference(
          backendId: 'dsh',
          executionId: 'run',
          interactionId: 'write-again',
          kind: 'approval',
          appSessionId: 1,
          payload: {'toolName': 'Write'},
        ),
        title: '另存路线',
        prompt: '允许另存一份吗？',
        actions: _approval.actions,
      ),
    ];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    await tester.tap(allow);
    expect(recorder.actions, ['allow-once']);
    await tester.pump(kDoubleTapTimeout);
    await tester.tap(allow);
    expect(recorder.actions, ['allow-once', 'allow-once']);
  });

  testWidgets('the first visible decision can be tapped during its short entry',
      (tester) async {
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await mount(tester, settle: false);
    expect(panelOffset(tester), 20);
    await tester.pump(const Duration(milliseconds: 40));
    expect(panelOffset(tester), inExclusiveRange(0, 20));
    await tester.tap(find.text('仅本次允许'));
    expect(recorder.actions, ['allow-once']);
    await tester.pumpAndSettle();
    expect(panelOffset(tester), 0);
  });

  testWidgets('grabbing the header interrupts entry without shifting the body',
      (tester) async {
    await mount(tester, settle: false);
    await tester.pump(const Duration(milliseconds: 45));
    final offset = panelOffset(tester);
    expect(offset, inExclusiveRange(0, 20));
    final press =
        await tester.startGesture(tester.getCenter(find.text('1 / 3')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(panelOffset(tester), offset);
    await press.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(panelOffset(tester), closeTo(offset + 24, .1));
    await press.up();
    await tester.pumpAndSettle();
    expect(panelOffset(tester), 0);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('a reduced motion panel is fully docked on its first frame',
      (tester) async {
    await mount(tester, reduce: true, settle: false);
    expect(panelOffset(tester), 0);
    await tester.tap(find.text('安静的街巷'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('pending questions open without a tap and can be collapsed', (
    tester,
  ) async {
    await mount(tester);
    expect(panel, findsOneWidget);
    expect(find.text('更想沿着哪种街道走？'), findsOneWidget);
    expect(open, findsNothing);
    await tester.tap(find.byTooltip('收起待处理事项'));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.byTooltip('待处理 3 项'), findsOneWidget);
    expect(tester.getSize(open).shortestSide, greaterThanOrEqualTo(44));
    final icon = tester.widget<Icon>(find.byIcon(AppChatIcon.pending.icon));
    expect(icon.size, AppChatIcon.pending.size);

    // A refreshed list of the same requests does not undo dismissal.
    final pending = container.read(
      chatBackendPendingInteractionsForSessionProvider(1).notifier,
    );
    pending.state = [_form, _approval];
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('dragging the header locks approval until the spring settles',
      (tester) async {
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await mount(tester);
    final top = tester.getTopLeft(panel).dy;
    final header = tester.getCenter(find.byTooltip('收起待处理事项'));
    final gesture = await tester.startGesture(header - const Offset(80, 0));
    await gesture.moveBy(const Offset(0, 26));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, closeTo(top + 26, .1));
    final approve = find.text('仅本次允许');
    await tester.tapAt(tester.getCenter(approve));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getTopLeft(panel).dy, inExclusiveRange(top, top + 26));
    await tester.tapAt(tester.getCenter(approve));
    await tester.pumpAndSettle();
    expect(recorder.actions, isEmpty);
    expect(tester.getTopLeft(panel).dy, top);
    await tester.tap(approve);
    expect(recorder.actions, ['allow-once']);
  });

  testWidgets('system back dismisses without submitting an approval',
      (tester) async {
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await mount(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 25));
    expect(panel, findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('仅本次允许')));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(open, findsOneWidget);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('an approval press held before dragging cannot commit on release',
      (tester) async {
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await mount(tester);
    final press =
        await tester.startGesture(tester.getCenter(find.text('仅本次允许')));
    final header = tester.getCenter(find.byTooltip('收起待处理事项'));
    final gesture = await tester.startGesture(header - const Offset(80, 0));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await press.up();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(recorder.actions, isEmpty);
  });

  testWidgets('an old exit cannot hide the next request or conversation',
      (tester) async {
    await mount(tester);
    await tester.tap(find.byTooltip('收起待处理事项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    expect(panel, findsOneWidget);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await tester.pumpAndSettle();
    expect(find.text('仅本次允许').hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('收起待处理事项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final group = container.read(currentGroupProvider.notifier);
    group.state = ChatGroup(id: 2, title: '另一会话');
    await tester.pump();
    expect(panel, findsNothing);
    group.state = ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    await tester.pumpAndSettle();
    expect(find.text('仅本次允许').hitTestable(), findsOneWidget);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('browsing shows only the new page from its own direction',
      (tester) async {
    await mount(tester);
    await tester.tap(find.byTooltip('查看下一项'));
    await tester.pump();
    final next = find.text('什么时候出发？');
    final fromRight = tester.getTopLeft(next).dx;
    expect(find.text('更想沿着哪种街道走？'), findsNothing);
    await tester.pumpAndSettle();
    expect(fromRight, greaterThan(tester.getTopLeft(next).dx));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    final previous = find.text('更想沿着哪种街道走？');
    final fromLeft = tester.getTopLeft(previous).dx;
    expect(next, findsNothing);
    await tester.pumpAndSettle();
    expect(fromLeft, lessThan(tester.getTopLeft(previous).dx));
    expect(recorder.actions, isEmpty);
  });

  testWidgets('a new approval opens after the user finishes editing a draft', (
    tester,
  ) async {
    final pending = container.read(
      chatBackendPendingInteractionsForSessionProvider(1).notifier,
    );
    pending.state = const [];
    final focus = container.read(focusNodeProvider);
    final editor = container.read(textControllerProvider);
    await mount(
      tester,
      editor: TextField(focusNode: focus, controller: editor),
    );
    await tester.enterText(find.byType(TextField), '另一个草稿');
    await tester.pump();
    pending.state = const [_approval];
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(focus.hasFocus, isTrue);
    expect(open, findsOneWidget);

    focus.unfocus();
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(find.text('仅本次允许'), findsOneWidget);
    expect(editor.text, '另一个草稿');
    expect(recorder.actions, isEmpty);
  });

  testWidgets('a different request opens after a manually dismissed question',
      (tester) async {
    final pending = container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier);
    pending.state = const [_form];
    await mount(tester);
    await tester.tap(find.byTooltip('收起待处理事项'));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);

    pending.state = const [_form, _approval];
    await tester.pumpAndSettle();
    expect(find.text('仅本次允许'), findsOneWidget);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('only offers pending requests in the selected conversation', (
    tester,
  ) async {
    final group = container.read(currentGroupProvider.notifier);
    group.state = ChatGroup(id: 2, backendId: 'dsh', title: '另一对话');
    await mount(tester);
    expect(panel, findsNothing);

    group.state = ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('arrow keys move the caret without changing the current question',
      (tester) async {
    await mount(tester);
    await tester.tap(find.byTooltip('查看下一项'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, '午后');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.selection.baseOffset, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.selection.baseOffset, 2);
    expect(recorder.actions, isEmpty);
  });

  testWidgets('taps during the transition cannot approve the next decision',
      (tester) async {
    await mount(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('查看下一项'));
      if (i == 0) await tester.pumpAndSettle();
    }
    await tester.pump();
    expect(panelOffset(tester), 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(panelOffset(tester), 0);
    final allow = find.text('仅本次允许');
    await tester.tapAt(tester.getCenter(allow));
    await tester.pumpAndSettle();
    expect(recorder.actions, isEmpty);
    await tester.tap(allow);
    expect(recorder.actions, ['allow-once']);
  });

  testWidgets(
      'approval buttons reflow without splitting their labels at double size',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    await mount(tester, scale: 2, reduce: true);
    final buttons =
        find.descendant(of: panel, matching: find.byType(IconButton));
    expect(buttons, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(
          tester.getSize(buttons.at(i)).shortestSide, greaterThanOrEqualTo(44));
    }
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('查看下一项'));
      await tester.pumpAndSettle();
    }
    final approval = find.text('仅本次允许');
    final reject = find.text('拒绝');
    expect(tester.getSize(approval).height,
        closeTo(tester.getSize(reject).height, .5));
    final primary = tester.getRect(find.byType(FilledButton));
    final secondary = tester.getRect(find.byType(OutlinedButton));
    expect(primary.shortestSide, greaterThanOrEqualTo(44));
    expect(secondary.shortestSide, greaterThanOrEqualTo(44));
    expect(primary.overlaps(secondary), isFalse);
    expect(tester.takeException(), isNull);
    expect(recorder.actions, isEmpty);
  });

  testWidgets(
      'submitting a question locks its selection even when revisiting a previous page',
      (tester) async {
    await mount(tester);
    await tester.tap(find.text('安静的街巷'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '午后');
    await tester.pumpAndSettle();
    final response = recorder.response = Completer<void>();
    await tester.tap(find.text('提交并继续'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(find.text('提交中'), findsOneWidget);
    await tester.tap(find.byTooltip('查看上一项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final choices =
        tester.widgetList<AppChoiceTile>(find.byType(AppChoiceTile));
    expect(choices, isNotEmpty);
    expect(choices.every((item) => item.onSelect == null), isTrue);
    expect(find.byWidgetPredicate((w) => w is ActionMark && w.running),
        findsOneWidget);
    response.complete();
    await tester.pumpAndSettle();
    expect(find.text('提交中'), findsNothing);
    expect(recorder.actions, ['answer']);
  });

  testWidgets('a pending approval stays locked after collapse and reopen',
      (tester) async {
    await mount(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('查看下一项'));
      await tester.pumpAndSettle();
    }
    final response = recorder.response = Completer<void>();
    await tester.tap(find.text('仅本次允许'));
    await tester.pump();
    await tester.tap(find.byTooltip('收起待处理事项'));
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('拒绝'));
    await tester.pump();
    expect(recorder.actions, ['allow-once']);
    expect(find.text('正在提交决定'), findsOneWidget);
    response.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在提交决定'), findsNothing);
  });

  testWidgets('a reconnected approval is independent of its stale request',
      (tester) async {
    await mount(tester);
    final pending = container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier);
    pending.state = const [_approval];
    await tester.pumpAndSettle();
    final original = recorder.response = Completer<void>();
    await tester.tap(find.text('仅本次允许'));
    await tester.pump();
    final old = _approval.reference;
    final replacement = ChatBackendPendingInteraction(
      reference: ChatBackendInteractionReference(
        appSessionId: old.appSessionId,
        backendId: old.backendId,
        executionId: old.executionId,
        interactionId: old.interactionId,
        kind: old.kind,
        payload: old.payload,
      ),
      title: '保存路线',
      prompt: '请重新确认要修改路线吗？',
      actions: _approval.actions,
    );
    expect(replacement.reference.presentationKey, old.presentationKey);
    expect(replacement.reference, isNot(same(old)));
    pending.state = [replacement];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在提交决定'), findsNothing);
    final current = recorder.response = Completer<void>();
    await tester.tap(find.text('拒绝'));
    await tester.pump();
    expect(recorder.actions, ['allow-once', 'reject']);
    original.completeError(StateError('obsolete connection'));
    await tester.pump();
    expect(find.text('无法提交决定，请重试'), findsNothing);
    expect(find.text('正在提交决定'), findsOneWidget);
    await tester.tap(find.text('仅本次允许'));
    expect(recorder.actions, ['allow-once', 'reject']);
    current.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在提交决定'), findsNothing);
  });

  testWidgets(
      'separate requests can proceed and a failed action can be retried',
      (tester) async {
    await mount(tester);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [
      _approval,
      ChatBackendPendingInteraction(
        reference: ChatBackendInteractionReference(
          backendId: 'dsh',
          executionId: 'run',
          interactionId: 'cancel-request',
          kind: 'action',
          appSessionId: 1,
        ),
        title: '撤销变更',
        prompt: '取消本次操作吗？',
        actions: ['cancel'],
      )
    ];
    await tester.pumpAndSettle();
    final approval = recorder.response = Completer<void>();
    await tester.tap(find.text('仅本次允许'));
    await tester.pump();
    await tester.tap(find.byTooltip('查看下一项'));
    await tester.pumpAndSettle();
    final failure = recorder.response = Completer<void>();
    await tester.tap(find.text('取消'));
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(recorder.actions, ['allow-once', 'cancel']);
    failure.completeError(StateError('not submitted'));
    await tester.pumpAndSettle();
    expect(find.text('无法提交远端交互'), findsOneWidget);
    recorder.response = null;
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(recorder.actions, ['allow-once', 'cancel', 'cancel']);
    expect(find.text('无法提交远端交互'), findsNothing);
    await tester.tap(find.byTooltip('查看上一项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在提交决定'), findsOneWidget);
    approval.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在提交决定'), findsNothing);
  });

  testWidgets(
      'browse and collapse preserve drafts without granting permissions',
      (tester) async {
    await mount(tester);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('什么时候出发？'), findsNothing);
    expect(find.text(_approval.prompt), findsNothing);
    await tester.tap(find.text('安静的街巷'));
    await tester.pumpAndSettle();
    await tester.drag(panel, const Offset(-210, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '午后');
    await tester.pump();
    await tester.tap(find.byTooltip('查看下一项'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(find.text(_approval.prompt), findsOneWidget);
    expect(find.textContaining('始终允许'), findsNothing);
    expect(find.text('午后'), findsNothing);
    await tester.drag(find.text('3 / 3'), const Offset(0, 85));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(container.read(pendingDecisionHeightProvider), 0);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('午后'), findsOneWidget);
    expect(recorder.actions, isEmpty);
    await tester.tap(find.text('提交并继续'));
    await tester.pumpAndSettle();
    expect(recorder.actions, ['answer']);
    expect(recorder.answers.single['answers'], [
      {
        'id': 'street',
        'selected': ['安静的街巷']
      },
      {'id': 'time', 'selected': <String>[], 'custom': '午后'},
    ]);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await tester.pumpAndSettle();
    expect(find.text('仅本次允许'), findsOneWidget);
    await tester.tap(find.text('仅本次允许'));
    await tester.pumpAndSettle();
    expect(recorder.actions, ['answer', 'allow-once']);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [];
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(open, findsNothing);
  });

  testWidgets(
      'narrow large text and reduced motion preserve keyboard navigation',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 540);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await mount(tester, reduce: true);
    expect(tester.getSize(panel).width, 300);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(recorder.actions, isEmpty);
  });

  testWidgets(
      'switching conversations closes the panel and keeps drafts isolated',
      (tester) async {
    await mount(tester);
    await tester.tap(find.text('安静的街巷'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '早晨');
    await tester.pump();
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '无关会话');
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(open, findsNothing);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(find.text('早晨'), findsOneWidget);
    expect(recorder.actions, isEmpty);
  });
}
