import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_follow_up_strip.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ProviderContainer scope;
  late FollowUpDispatchQueue queue;

  Future<void> pumpStrip(
    WidgetTester tester, {
    bool reducedMotion = false,
    bool canSteer = true,
    double keyboard = 0,
    bool withComposer = false,
    bool withTimeline = false,
    double scale = 1,
    double width = 320,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, withComposer ? 568 : 640);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    scope = ProviderContainer(overrides: [
      voiceInputControllerProvider.overrideWithValue(null),
      chatBackendCapabilitiesProvider.overrideWithValue(ChatBackendCapabilities(
          canQueueInput: true,
          canSteer: canSteer,
          canStop: true,
          canAttachFiles: true)),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    scope
        .read(selectedChatSendNotifierProvider)
        .setPhase(ChatSendPhase.streamingResponse);
    queue = scope.read(followUpDispatchQueueProvider(1));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: reducedMotion ? AppTheme.dark() : AppTheme.light(),
        home: MediaQuery(
          data: MediaQueryData.fromView(tester.view).copyWith(
              disableAnimations: reducedMotion,
              textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: withTimeline
                ? Column(
                    children: [
                      Expanded(
                        child: ListView(
                          key: const ValueKey('history'),
                          controller: scope.read(scrollControllerProvider),
                          children: const [SizedBox(height: 2400)],
                        ),
                      ),
                      const ChatInput(),
                    ],
                  )
                : withComposer
                    ? const Padding(
                        padding: EdgeInsets.only(top: 50),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: ChatInput(),
                        ),
                      )
                    : const Padding(
                        padding: EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(child: ChatFollowUpStrip()),
                            SizedBox(
                                height:
                                    144), // Multiline editor below the queue.
                          ],
                        ),
                      ),
          ),
        ),
      ),
    ));
  }

  void enqueue(String text, {List<ChatAttachment> attachments = const []}) {
    queue.enqueue(
        groupId: 1,
        request: SendMessageRequest(
          text: text,
          attachments: attachments,
          dispatchMode: SendMessageDispatchMode.queue,
        ));
  }

  testWidgets('a stopped first send can be edited without overwriting a draft',
      (tester) async {
    await pumpStrip(tester);
    final entry = queue.trackPrimarySend(
        1, const SendMessageRequest(text: 'First message before the wait'));
    await tester.pump();
    expect(find.text('First message before the wait'), findsNothing);

    final editor = scope.read(textControllerProvider);
    editor.text = 'A second message under edit';
    queue.reject([entry], cancelled: true);
    await tester.pumpAndSettle();
    expect(find.byTooltip('发送已停止'), findsOneWidget);
    await tester.tap(find.byTooltip('放回输入框'));
    await tester.pumpAndSettle();
    expect(editor.text, 'A second message under edit');
    expect(queue.entriesForGroup(1), [entry]);

    editor.clear();
    await tester.tap(find.byTooltip('放回输入框'));
    await tester.pumpAndSettle();
    expect(editor.text, 'First message before the wait');
    expect(queue.entriesForGroup(1), isEmpty);
  });

  testWidgets(
      'shows three newest single-line previews and folds earlier ones in place',
      (tester) async {
    await pumpStrip(tester);
    for (var index = 1; index <= 5; index++) {
      enqueue('第 $index 条\n第二行');
    }
    await tester.pumpAndSettle();
    expect(find.text('第 2 条 第二行'), findsNothing);
    expect(find.text('+2'), findsOneWidget);
    expect(find.byTooltip('已排到下一轮'), findsNWidgets(3));
    expect(find.textContaining('已排到下一轮'), findsNothing);
    for (final action in [
      AppChatIcon.queued,
      AppChatIcon.promote,
      AppChatIcon.undo,
      AppChatIcon.expand,
    ]) {
      final icons = find.byIcon(action.icon);
      expect(icons, findsNWidgets(action == AppChatIcon.expand ? 1 : 3));
      expect(tester.widget<Icon>(icons.first).size,
          closeTo(action.opticalSize, 0.01));
    }
    expect(tester.getSize(find.byTooltip('撤回追加').first), const Size.square(44));
    final first = find.text('第 3 条 第二行');
    final last = find.text('第 5 条 第二行');
    expect(
        tester.getTopLeft(last).dy, greaterThan(tester.getTopLeft(first).dy));
    expect(tester.widget<Text>(last).maxLines, 1);
    expect(tester.widget<Text>(last).overflow, TextOverflow.ellipsis);

    await tester.tap(find.byTooltip('展开更早的 2 条消息'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 条 第二行').hitTestable(), findsOneWidget);
    expect(find.byTooltip('已排到下一轮'), findsNWidgets(5));
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.byTooltip('收起较早消息'));
    await tester.pumpAndSettle();
    enqueue('新消息');
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(find.text('新消息').hitTestable(), findsOneWidget);
    expect(find.text('+3'), findsOneWidget);
  });

  testWidgets(
      'compact preview frees the leading column and keeps actions separate',
      (tester) async {
    await pumpStrip(tester);
    for (var i = 0; i < 5; i++) {
      enqueue('原消息 $i');
    }
    await tester.pumpAndSettle();
    final fold = tester
        .getRect(find.byKey(const ValueKey('chat-follow-up-fold-target')));
    final promote = tester.getRect(find.byTooltip('立即引导').first);
    final undo = tester.getRect(find.byTooltip('撤回追加').first);
    final panel =
        tester.getRect(find.byKey(const ValueKey('chat-follow-up-panel')));
    final text = tester.getRect(find.text('原消息 2'));
    expect(panel.height, lessThanOrEqualTo(132));
    expect(text.width, greaterThanOrEqualTo(panel.width - 120));
    expect(tester.getBottomLeft(find.text('+2')).dy, lessThan(text.top));
    expect(fold.width, greaterThanOrEqualTo(44));
    expect(fold.height, greaterThanOrEqualTo(44));
    expect(fold.overlaps(promote), isFalse);
    expect(promote.overlaps(undo), isFalse);
    expect(promote.overlaps(tester.getRect(find.byTooltip('立即引导').at(1))),
        isFalse);
    expect(
        tester.getCenter(find.text('原消息 3')).dy - text.center.dy, lessThan(44));
    final steer = tester.getCenter(find.byIcon(AppChatIcon.promote.icon).first);
    final restore = tester.getCenter(find.byIcon(AppChatIcon.undo.icon).first);
    expect(restore.dx - steer.dx, lessThan(44));
    expect(promote.contains(steer), isTrue);
    expect(undo.contains(restore), isTrue);
    await tester.longPressAt(Offset(fold.center.dx, text.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('原消息 2'), findsNWidgets(2));
    expect(find.text('原消息 1'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tapAt(steer);
    await tester.pumpAndSettle();
    expect(queue.entriesForGroup(1)[2].stage, FollowUpStage.waiting);
  });

  testWidgets(
      'user reading minimizes previews, manual expansion survives scrolling',
      (tester) async {
    await pumpStrip(tester, withTimeline: true, width: 390);
    for (var i = 1; i <= 5; i++) {
      enqueue('待读 $i');
    }
    await tester.pumpAndSettle();
    final scroll = scope.read(scrollControllerProvider);
    final history = find.byKey(const ValueKey('history'));
    final summary = find.byKey(const ValueKey('chat-follow-up-summary'));
    void latest() => scroll.jumpTo(scroll.position.maxScrollExtent);

    latest();
    scroll.jumpTo(300);
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    latest();
    await tester.drag(history, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(summary, findsOneWidget);
    expect(tester.getSize(summary).height, 44);
    expect(find.byTooltip('查看 5 条追加消息'), findsOneWidget);
    expect(find.text('待读 5'), findsNothing);
    await tester.tap(summary);
    await tester.pumpAndSettle();
    expect(find.text('待读 5'), findsOneWidget);
    await tester.drag(history, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    await tester.tap(find.byTooltip('展开更早的 2 条消息'));
    await tester.pumpAndSettle();
    latest();
    await tester.drag(history, const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(find.text('待读 1').hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('收起较早消息'));
    await tester.pumpAndSettle();
    latest();
    await tester.drag(history, const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(summary, findsOneWidget);
    latest();
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    expect(find.text('待读 5'), findsOneWidget);
  });

  testWidgets('editing and returning to latest both restore the visible queue',
      (tester) async {
    await pumpStrip(tester, withTimeline: true, reducedMotion: true);
    for (var i = 1; i <= 4; i++) {
      enqueue('消息 $i');
    }
    await tester.pumpAndSettle();
    final scroll = scope.read(scrollControllerProvider);
    final history = find.byKey(const ValueKey('history'));
    final summary = find.byKey(const ValueKey('chat-follow-up-summary'));
    Future<void> read() async {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.drag(history, const Offset(0, 260));
      await tester.pumpAndSettle();
      expect(summary, findsOneWidget);
    }

    await read();
    scope.read(scrollToLatestRequestProvider.notifier).state++;
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    await read();
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    await read();
    await tester.enterText(find.byType(TextField), '我的草稿');
    await tester.pumpAndSettle();
    expect(summary, findsNothing);
    expect(find.text('消息 4'), findsOneWidget);
    expect(scope.read(textControllerProvider).text, '我的草稿');
  });

  testWidgets('large type reserves a separate header above preview text',
      (tester) async {
    await pumpStrip(tester, scale: 2, width: 430);
    for (var i = 1; i <= 5; i++) {
      enqueue('放大消息 $i');
    }
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('+2')).dy,
        lessThan(tester.getTopLeft(find.text('放大消息 3')).dy));
    await tester.tap(find.byTooltip('展开更早的 2 条消息'));
    await tester.pumpAndSettle();
    expect(find.text('放大消息 1').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'large queue scrolls without covering the composer in reduced motion',
      (tester) async {
    await pumpStrip(tester, reducedMotion: true, keyboard: 360);
    for (var i = 1; i <= 40; i++) {
      enqueue('消息 $i');
    }
    await tester.pump();
    expect(find.text('消息 40').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('展开更早的 38 条消息'));
    await tester.pump();
    expect(find.text('消息 1').hitTestable(), findsOneWidget);
    expect(
        tester
            .getSize(find.byKey(const ValueKey('chat-follow-up-panel')))
            .height,
        lessThan(110));
    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(find.text('消息 1').hitTestable(), findsNothing);
    expect(find.byTooltip('收起较早消息').hitTestable(), findsOneWidget);

    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: 'B');
    await tester.pump();
    expect(find.textContaining('消息 '), findsNothing);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    await tester.pump();
    expect(find.text('+38'), findsOneWidget);
    expect(find.text('消息 40').hitTestable(), findsOneWidget);
  });

  testWidgets(
      'a small keyboard, multiline draft and document keep queue and send reachable',
      (tester) async {
    await pumpStrip(tester, withComposer: true, keyboard: 288);
    for (var i = 1; i <= 5; i++) {
      enqueue('待发 $i');
    }
    await tester.pumpAndSettle();
    expect(find.byTooltip('已排到下一轮'), findsNWidgets(3));
    await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行');
    scope.read(composerAttachmentsProvider.notifier).state = [
      ChatAttachment(
        localId: 'file',
        kind: ChatAttachmentKind.document,
        source: ChatAttachmentSource.localFile,
        fileName: '路线.md',
        mimeType: 'text/markdown',
        status: ChatAttachmentStatus.ready,
      ),
    ];
    await tester.pumpAndSettle();
    final queueRect =
        tester.getRect(find.byKey(const ValueKey('chat-follow-up-panel')));
    final dock = tester.getRect(find.byKey(const ValueKey('chat-input-dock')));
    expect(queueRect.bottom, lessThan(dock.top));
    expect(queueRect.height, greaterThanOrEqualTo(44));
    expect(find.text('待发 5').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-input-send-button')).hitTestable(),
        findsOneWidget);
    await tester.tap(find.byTooltip('展开更早的 4 条消息'));
    await tester.pumpAndSettle();
    expect(find.text('待发 1').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('only the chosen unclaimed message can be promoted or withdrawn',
      (tester) async {
    await pumpStrip(tester);
    enqueue('下轮');
    enqueue('本轮');
    await tester.pumpAndSettle();
    final target =
        find.ancestor(of: find.text('本轮'), matching: find.byType(Row)).first;
    await tester
        .tap(find.descendant(of: target, matching: find.byTooltip('立即引导')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('补充待处理'), findsOneWidget);
    expect(find.byTooltip('立即引导'), findsOneWidget);
    final batch = queue.takeSteerForPlanner(1);
    expect(batch.single.request.text, '本轮');
    await tester.pump();
    expect(find.byTooltip('撤回追加'), findsOneWidget);
    expect(find.byTooltip('正在加入本轮'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    queue.acknowledge(batch);
    await tester.pumpAndSettle();
    expect(find.byTooltip('已加入本轮'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      enqueue('待发 $i');
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(queue.entriesForGroup(1).length, 5);
    expect(queue.entriesForGroup(1).first.request.text, '下轮');
    expect(find.text('+2'), findsOneWidget);
  });

  testWidgets(
      'withdraw restores full text, caret and attachment without resending',
      (tester) async {
    await pumpStrip(tester, canSteer: false);
    const original = '  第一行\n第二行  ';
    final file = ChatAttachment.image(
        localId: 'photo',
        fileName: 'photo.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready);
    enqueue(original, attachments: [file]);
    await tester.pumpAndSettle();
    expect(find.byTooltip('立即引导'), findsNothing);
    await tester.tap(find.byTooltip('撤回追加'));
    await tester.pumpAndSettle();
    expect(queue.entriesForGroup(1), isEmpty);
    final draft = scope.read(activeComposerDraftProvider);
    expect(draft.text.text, original);
    expect(draft.text.selection.extentOffset, original.length);
    expect(draft.document.plainText, original);
    expect(scope.read(composerAttachmentsProvider), [file]);
  });

  testWidgets(
      'withdraw preserves a newer draft and leaves a non-dispatchable receipt',
      (tester) async {
    await pumpStrip(tester);
    enqueue('先前内容');
    final draft = scope.read(activeComposerDraftProvider);
    draft.text.text = '继续写';
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤回追加'));
    await tester.pumpAndSettle();
    expect(draft.text.text, '继续写');
    expect(queue.takeNextTurn(1), isEmpty);
    expect(find.byTooltip('追加已取消'), findsOneWidget);
    draft.text.clear();
    await tester.tap(find.byTooltip('放回输入框'));
    await tester.pumpAndSettle();
    expect(draft.text.text, '先前内容');
    expect(queue.entriesForGroup(1), isEmpty);
  });

  testWidgets(
      'rechecks ownership and claims before handling old action callbacks',
      (tester) async {
    await pumpStrip(tester);
    enqueue('稿件 A');
    await tester.pumpAndSettle();
    VoidCallback action(String label) => tester
        .widget<IconButton>(find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == label))
        .onPressed!;
    final promote = action('立即引导');
    final undo = action('撤回追加');
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: 'B');
    promote();
    undo();
    expect(queue.entriesForGroup(1).single.stage, FollowUpStage.queued);
    expect(scope.read(textControllerProvider).text, isEmpty);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'A');
    scope
        .read(selectedChatSendNotifierProvider)
        .setPhase(ChatSendPhase.awaitingConfirmation);
    promote();
    expect(queue.entriesForGroup(1).single.stage, FollowUpStage.queued);
    final claimed = queue.takeNextTurn(1);
    undo();
    expect(claimed.single.stage, FollowUpStage.sending);
    expect(scope.read(textControllerProvider).text, isEmpty);
    queue.acknowledge(claimed);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
