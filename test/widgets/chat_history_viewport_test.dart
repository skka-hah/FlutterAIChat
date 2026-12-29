import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../helpers/fake_webview_platform.dart';

const _frame = Duration(milliseconds: 16);
const _overlay = 92.0;
const _latest = '最新一轮回复';

List<ChatMessage> _history(int from, int until,
        {bool mixed = true, bool denseTail = false}) =>
    [
      for (var i = from; i < until; i++) ...[
        ChatMessage(
          id: 2 * i + 1,
          text: '问题 $i',
          role: MessageRole.user,
          timestamp: DateTime.utc(2026, 1, 1, 0, i),
          status: MessageStatus.completed,
        ),
        ChatMessage(
          id: 2 * i + 2,
          text: i == 39
              ? _latest
              : mixed && (denseTail ? i >= 31 : i % 4 == 2)
                  ? '## 记录 $i\n\n${'一段有换行的说明，包含**需要核对**的条件。\n\n' * 12}'
                  : '回复 $i',
          role: MessageRole.assistant,
          timestamp: DateTime.utc(2026, 1, 1, 0, i, 20),
          status: MessageStatus.completed,
          payloadJson: {'isFinalAnswer': true, 'agentTurnId': i + 1},
        ),
      ],
    ];

class _Artifacts extends Fake implements ArtifactFileStorageService {
  @override
  ArtifactSourceVersion? sourceVersionSync(String relativePath) => null;

  @override
  String readArtifactSourceSync(String relativePath) =>
      '<div>Weekly plan</div>';
}

class _Pages extends Fake implements ChatController {
  final ready = Completer<void>();
  late ProviderContainer scope;
  int calls = 0;
  @override
  Future<void> loadMoreMessages({bool newer = false}) async {
    calls++;
    await ready.future;
    scope
        .read(selectedMessagesNotifierProvider)
        .insertMessages(0, _history(0, 20));
    scope.read(hasMoreMessagesProvider.notifier).state = !lastPage;
  }

  bool lastPage = true;
}

void main() {
  late ProviderContainer scope;
  late _Pages pages;
  late ScrollController scroll;
  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 780);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    pages = _Pages();
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      chatControllerProvider.overrideWithValue(pages),
      artifactFileStorageServiceProvider.overrideWithValue(_Artifacts()),
    ]);
    pages.scope = scope;
    scroll = scope.read(scrollControllerProvider);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 7, title: '笔记');
    scope.read(chatBottomOverlayHeightProvider.notifier).state = _overlay;
    scope.read(hasMoreMessagesProvider.notifier).state = false;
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

  void load({bool mixed = true, bool denseTail = false}) {
    scope
        .read(selectedMessagesNotifierProvider)
        .setMessages(_history(20, 40, mixed: mixed, denseTail: denseTail));
    scope.read(isInitializingProvider.notifier).state = false;
  }

  final lastReply = find
      .byWidgetPredicate((w) => w is FinalResponseBlock && w.text == _latest);

  testWidgets('resuming reads a visible result and preserves an older anchor',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pumpAndSettle();
    final reading = scope.read(chatReadingPositionProvider);

    Future<void> lifecycle(List<AppLifecycleState> states) async {
      for (final state in states) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }

    const pause = [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ];
    const resume = [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ];
    void deliver(int id) {
      final result = ChatMessage(
        id: id,
        text: '后台结果 $id',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        payloadJson: {'isFinalAnswer': true},
      );
      scope.read(selectedMessagesNotifierProvider).addMessage(result);
      reading.noteDeliveredResult(7, result);
    }

    await lifecycle(pause);
    expect(scope.read(chatReaderForegroundProvider), isFalse);
    deliver(82);
    expect(reading.newResultId(7, []), 82);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await lifecycle(resume);
    await tester.pumpAndSettle();
    expect(reading.newResultId(7, []), isNull);

    scroll.jumpTo(12);
    await tester.pumpAndSettle();
    reading.save(7, 42);
    await lifecycle(pause);
    deliver(84);
    await lifecycle(resume);
    await tester.pumpAndSettle();
    expect(reading.newResultId(7, []), 84);
    expect(reading.get(7), 42);
  });

  // Sample the frame just painted, before the list's own post-frame jumps can
  // change the controller or the coordinates returned by the render objects.
  Future<double?> edge(WidgetTester tester, Finder target,
      {bool top = false}) async {
    double? value;
    tester.binding.addPostFrameCallback((_) {
      if (target.evaluate().length != 1) return;
      final rect = tester.getRect(target);
      if (rect.isFinite && !rect.isEmpty) value = top ? rect.top : rect.bottom;
    });
    // Idle frames are normally skipped by the test binding.
    tester.binding.scheduleFrame();
    await tester.pump(_frame);
    return value;
  }

  testWidgets(
      'cold history shows the newest answer above the composer on the first painted frame',
      (tester) async {
    await open(tester);
    load();
    final samples = [for (var i = 0; i < 8; i++) await edge(tester, lastReply)];
    final bottom =
        tester.getRect(find.byType(ChatMessageList)).bottom - _overlay;
    expect(samples, everyElement(inInclusiveRange(bottom - 55, bottom)),
        reason: 'Answer bottom by frame: $samples');
    expect(samples, everyElement(closeTo(samples.last!, 1)));
  });

  testWidgets(
      'the last reply is still reachable after estimates settle for a mixed history',
      (tester) async {
    await open(tester);
    load(denseTail: true);
    await tester.pumpAndSettle();
    expect(lastReply, findsOneWidget);
    final bottom =
        tester.getRect(find.byType(ChatMessageList)).bottom - _overlay;
    expect(tester.getRect(lastReply).bottom,
        inInclusiveRange(bottom - 55, bottom));
  });

  final preview = find.byType(ArtifactPreviewSurface);
  Future<FakePlatformWebViewController> openArtifact(
      WidgetTester tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await open(tester);
    scope.read(selectedMessagesNotifierProvider).setMessages([
      ..._history(20, 40, mixed: false),
      ChatMessage(
        id: 120,
        text: '已生成计划',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        timestamp: DateTime.utc(2026, 1, 1, 0, 39, 10),
        payloadJson: const {
          'toolName': 'create_visualization',
          'providerCallId': 'plan-1',
          'status': 'success',
          'summary': '已生成计划',
          'data': {
            'artifactId': 'plan',
            'title': '本周安排',
            'type': 'html',
            'sourcePath': '/workspaces/.default/artifacts/plan.html',
          },
        },
      ),
    ]);
    scope.read(isInitializingProvider.notifier).state = false;
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(preview, findsOneWidget);
    expect(lastReply, findsOneWidget);
    return web.controllers.single;
  }

  testWidgets(
      'a restored Artifact reporting its height late keeps the last answer in view',
      (tester) async {
    final controller = await openArtifact(tester);
    final before = tester.getRect(lastReply).bottom;
    expect(before, inInclusiveRange(620, 688));
    final height = controller.javaScriptChannels['ArtifactHeight']!;
    height.onMessageReceived(const JavaScriptMessage(message: '850'));
    final samples = [
      for (var i = 0; i < 13; i++) await edge(tester, lastReply)
    ];
    expect(tester.getSize(preview).height, 850);
    expect(samples, everyElement(closeTo(before, 1)),
        reason: 'Answer after resize: $samples');
  });

  testWidgets(
      'a late Artifact resize leaves the reader on the earlier question after a drag',
      (tester) async {
    final controller = await openArtifact(tester);
    await tester.dragFrom(const Offset(180, 108), const Offset(0, 230));
    await tester.pumpAndSettle();
    final question = find.text('问题 38');
    final before = tester.getTopLeft(question).dy;
    expect(before, inInclusiveRange(40, 460));
    expect(tester.getTopLeft(preview).dy, greaterThan(before));
    final height = controller.javaScriptChannels['ArtifactHeight']!;
    height.onMessageReceived(const JavaScriptMessage(message: '850'));
    final samples = [
      for (var i = 0; i < 13; i++) await edge(tester, question, top: true)
    ];
    expect(tester.getSize(preview).height, 850);
    expect(samples, everyElement(closeTo(before, 1)),
        reason: 'Earlier question after resize: $samples');
  });

  testWidgets(
      'a cached Artifact growing above the header keeps the reader in place',
      (tester) async {
    final controller = await openArtifact(tester);
    scope.read(selectedMessagesNotifierProvider).setMessages([
      ...scope.read(messagesProvider),
      ..._history(40, 52, mixed: false),
    ]);
    await tester.pump();
    scroll.jumpTo(scroll.offset + tester.getRect(preview).bottom + 12);
    await tester.pump();
    expect(tester.getRect(preview).bottom, lessThan(0));
    final question = find.text('问题 40');
    final before = tester.getRect(question).top;
    expect(before, inInclusiveRange(45, 500));
    controller.javaScriptChannels['ArtifactHeight']!
        .onMessageReceived(const JavaScriptMessage(message: '850'));
    final samples = [
      for (var i = 0; i < 13; i++) await edge(tester, question, top: true)
    ];
    expect(tester.getSize(preview).height, 850);
    expect(samples, everyElement(closeTo(before, 1)),
        reason: 'Reader after resize: $samples');
  });

  testWidgets(
      'a drag started on first display takes ownership before any delayed jump',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pump();
    final question = find.text('问题 38');
    final start = tester.getTopLeft(question).dy;
    final finger = await tester.startGesture(const Offset(176, 264));
    await finger.moveBy(const Offset(0, 40));
    await finger.moveBy(const Offset(0, 105));
    final samples = [
      for (var i = 0; i < 5; i++) await edge(tester, question, top: true)
    ];
    await finger.up();
    expect(samples.first, greaterThan(start + 80),
        reason: 'The gesture should move the visible question: $samples');
    expect(samples, everyElement(closeTo(samples.first!, 1)),
        reason: 'The message should stay under a stationary finger.');
  });

  testWidgets('an old fling cannot move a newly selected cached history',
      (tester) async {
    await open(tester);
    load();
    await tester.pumpAndSettle();
    scope
        .read(messagesForGroupProvider(8).notifier)
        .setMessages(_history(20, 40, mixed: false));
    await tester.fling(
        find.byType(CustomScrollView), const Offset(0, 310), 2200);
    await tester.pump(_frame);
    expect(scroll.position.isScrollingNotifier.value, isTrue);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 8, title: '另一会话');
    final samples = [
      for (var i = 0; i < 12; i++) await edge(tester, lastReply)
    ];
    expect(samples, everyElement(inInclusiveRange(630, 688)),
        reason: 'New group: $samples');
    expect(samples, everyElement(closeTo(samples.first!, 1)));
  });

  testWidgets('reading position is saved if the drag ends during pagination',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pumpAndSettle();
    scope.read(hasMoreMessagesProvider.notifier).state = true;
    await tester.pump();
    scroll.jumpTo(14);
    await tester.pump();
    expect(pages.calls, 1);
    final first = find.text('问题 20');
    final before = tester.getRect(first);
    expect(before.top, lessThan(60));
    expect(before.bottom, greaterThan(60));
    pages.ready.complete();
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(first).top, closeTo(before.top, 1));
    expect(scope.read(chatReadingPositionProvider).get(7), 41);
  });

  testWidgets('an input between page delivery and layout cannot fetch twice',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pumpAndSettle();
    pages.lastPage = false;
    scope.read(hasMoreMessagesProvider.notifier).state = true;
    await tester.pump();
    scroll.jumpTo(32);
    await tester.pump();
    expect(pages.calls, 1);
    pages.ready.complete();
    await tester.idle();
    scroll.jumpTo(34);
    await tester.idle();
    await tester.pump();
    expect(pages.calls, 1);
  });

  testWidgets('composer height changes follow the tail only while reading it',
      (tester) async {
    await open(tester);
    load(denseTail: true);
    final before = await edge(tester, lastReply);
    expect(before, isNotNull);
    scope.read(chatBottomOverlayHeightProvider.notifier).state += 90;
    expect(await edge(tester, lastReply), closeTo(before! - 90, 1));

    scroll.jumpTo(24);
    await tester.pump();
    final top = find.text('问题 21');
    final y = tester.getTopLeft(top).dy;
    scope.read(chatBottomOverlayHeightProvider.notifier).state += 80;
    expect(await edge(tester, top, top: true), closeTo(y, 1));
    scope.read(scrollToLatestRequestProvider.notifier).state++;
    expect(await edge(tester, lastReply), closeTo(before - 170, 1));
    expect(scroll.position.extentAfter, closeTo(0, .5));
  });

  testWidgets('a very tall first row cannot hide the requested history anchor',
      (tester) async {
    await open(tester);
    scope.read(chatHistoryTargetProvider.notifier).state =
        const ChatHistoryTarget(7, 65, restoring: true, ready: true);
    scope.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
          id: 1,
          text: 'Long paragraph. ' * 1300,
          role: MessageRole.user,
          timestamp: DateTime.utc(2025),
          status: MessageStatus.completed),
      ..._history(20, 40, mixed: false),
    ]);
    scope.read(isInitializingProvider.notifier).state = false;
    expect(await edge(tester, find.text('问题 32'), top: true),
        inInclusiveRange(56, 100));
  });

  testWidgets('restore opens the saved row in the first painted frame',
      (tester) async {
    await open(tester);
    scope.read(chatHistoryTargetProvider.notifier).state =
        const ChatHistoryTarget(7, 65, restoring: true, ready: true);
    load();
    final question = find.text('问题 32');
    final y = await edge(tester, question, top: true);
    expect(y, inInclusiveRange(56, 100));
    expect(await edge(tester, question, top: true), closeTo(y!, 1));
    expect(scope.read(chatHistoryTargetProvider), isNull);
    expect(scroll.position.extentAfter, greaterThan(400));
  });

  testWidgets('a late page uses the position reached during its read',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pumpAndSettle();
    scope.read(hasMoreMessagesProvider.notifier).state = true;
    await tester.pump();
    scroll.jumpTo(32);
    await tester.pump();
    expect(pages.calls, 1);
    scroll.jumpTo(560);
    await tester.pump();
    final question = find.text('问题 25');
    final before = tester.getTopLeft(question).dy;
    expect(before, inInclusiveRange(56, 600));
    pages.ready.complete();
    await tester.idle();
    expect(await edge(tester, question, top: true), closeTo(before, 1));
  });

  testWidgets(
      'prepending a mixed page keeps the same visible question at the same screen position',
      (tester) async {
    await open(tester);
    load(mixed: false);
    await tester.pumpAndSettle();
    scope.read(hasMoreMessagesProvider.notifier).state = true;
    await tester.pump();
    scroll.jumpTo(32);
    await tester.pump();
    expect(pages.calls, 1);
    final question = find.text('问题 21');
    final before = tester.getTopLeft(question).dy;
    expect(before, inInclusiveRange(56, 360));
    pages.ready.complete();
    await tester.idle();
    final samples = [
      for (var i = 0; i < 8; i++) await edge(tester, question, top: true)
    ];
    expect(samples, everyElement(closeTo(before, 1)),
        reason: 'Question top by frame: $samples');
    expect(pages.calls, 1);
  });
}
