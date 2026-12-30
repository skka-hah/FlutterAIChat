import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/assistant_task.dart';
import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/debug/debug_test_case.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/chat_top_bar_button.dart';
import 'package:ai_chat/widgets/chat_drawer_gestures.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/chat_message_list_skeleton.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/animations/message_growth_animation.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_card.dart';
import 'package:ai_chat/widgets/tool_confirmation/tool_confirmation_bottom_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      'sending the first draft keeps starters hidden until storage settles',
      (tester) async {
    final storage = _PendingGroupStorage();
    final scope = _createChatPageTestContainer(
      stubSend: false,
      additionalOverrides: [databaseProvider.overrideWithValue(storage)],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    scope.read(currentGroupProvider.notifier).state = ChatGroup(title: '新对话');
    scope.read(isInitializingProvider.notifier).state = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('chat-input-field'));
    expect(find.text('解释').hitTestable(), findsOneWidget);
    await tester.enterText(field, '我的问题');
    await tester.pumpAndSettle();
    expect(find.text('解释'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-input-send-button')));
    await tester.pump();
    expect(scope.read(sendPhaseProvider), ChatSendPhase.preparing);
    expect(scope.read(textControllerProvider).text, isEmpty);
    expect(find.text('解释').hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('今天想聊点什么？'), findsNothing);
    expect(find.text('解释'), findsNothing);

    storage.group.completeError(StateError('save failed'), StackTrace.empty);
    await tester.pumpAndSettle();
    expect(scope.read(sendPhaseProvider), ChatSendPhase.idle);
    await tester.tap(find.byTooltip('放回输入框'));
    await tester.pumpAndSettle();
    expect(scope.read(textControllerProvider).text, '我的问题');
    expect(find.text('解释'), findsNothing);
    await tester.enterText(field, '');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('解释').hitTestable(), findsOneWidget);
  });

  for (final first in [true, false]) {
    testWidgets(
        '${first ? "first" : "next"} sent bubble keeps entering across its database ID assignment',
        (tester) async {
      final scope = _createChatPageTestContainer();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
      });
      final selection = scope.read(currentGroupProvider.notifier);
      selection.state = ChatGroup(id: first ? null : 9, title: '对话');
      scope.read(isInitializingProvider.notifier).state = false;
      if (!first) _seedShortChatHistory(scope);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ));
      await tester.pumpAndSettle();
      final growth = find.byType(MessageGrowthAnimation);
      expect(growth, findsNothing);

      // Mirror the coordinator's draft promotion, live append and in-place ID.
      if (first) selection.state = selection.state!.copyWith(id: 9);
      final send = scope.read(selectedChatSendNotifierProvider);
      send.setPhase(ChatSendPhase.preparing);
      final question = ChatMessage(
        text: '新问题',
        timestamp: DateTime(2026, 6, 1, 13),
        role: MessageRole.user,
        status: MessageStatus.completed,
      );
      scope.read(pendingPinnedUserMessageStableKeyProvider.notifier).state =
          'user-${question.timestamp.microsecondsSinceEpoch}';
      scope.read(selectedMessagesNotifierProvider).addMessage(question);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(growth, findsOneWidget);
      final bubble = find.text(question.text);
      final element = tester.element(bubble);
      final top = tester.getTopLeft(bubble).dy;
      double opacity() => tester
          .widget<Opacity>(
              find.descendant(of: growth, matching: find.byType(Opacity)).first)
          .opacity;
      final middle = opacity();
      expect(middle, inExclusiveRange(0, 1));

      question.id = 30;
      send.update(phase: ChatSendPhase.streamingResponse, isGenerating: true);
      await tester.pump();
      expect(tester.element(bubble), same(element));
      expect(tester.getTopLeft(bubble).dy, closeTo(top, .01));
      expect(opacity(), middle);
      await tester.pump(const Duration(milliseconds: 40));
      expect(opacity(), inExclusiveRange(middle, 1));
      await tester.pump(const Duration(milliseconds: 180));
      expect(opacity(), 1);
    });
  }

  testWidgets('assistant avatar follows work and real pending questions',
      (tester) async {
    final scope = _createChatPageTestContainer(
      additionalOverrides: [assistantHomeGroupIdProvider.overrideWithValue(2)],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    final assistant = ChatGroup(id: 2, title: '个人助手');
    final selection = scope.read(currentGroupProvider.notifier);
    selection.state = assistant;
    scope.read(isInitializingProvider.notifier).state = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pump();

    final avatar = find.byKey(const ValueKey('header-assistant-avatar'));
    AssistantAvatarButton header() =>
        tester.widget<AssistantAvatarButton>(avatar);
    final send = scope.read(chatSendStateForGroupProvider(2).notifier);
    expect(header().activity, AssistantAvatarActivity.idle);
    expect(header().reactToActivity, isTrue);

    send.setPhase(ChatSendPhase.queued);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.idle);

    send.setPhase(ChatSendPhase.preparing);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.working);

    send.setPhase(ChatSendPhase.executingTool);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.working);

    send.setPhase(ChatSendPhase.awaitingConfirmation);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.idle);

    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
    scaffold.openDrawer();
    await tester.pumpAndSettle();
    expect(header().reactToActivity, isFalse);
    scaffold.closeDrawer();
    await tester.pumpAndSettle();
    expect(header().reactToActivity, isTrue);

    final navigator = Navigator.of(tester.element(avatar));
    unawaited(navigator.push<void>(PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => const Material(),
    )));
    await tester.pump();
    expect(header().reactToActivity, isFalse);

    send.setPhase(ChatSendPhase.idle);
    scope.read(selectedMessagesNotifierProvider).addMessage(ChatMessage(
          id: 8,
          text: '需要更多信息',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.askUserQuestionPrompt,
          payloadJson: const {
            'type': 'prompt',
            'agentTurnId': 42,
            'status': 'awaitingResponse',
            'questions': [
              {
                'id': 'city',
                'header': '城市',
                'question': '你要查询哪座城市？',
                'multiSelect': false,
                'options': [],
              },
            ],
          },
        ));
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.needsInput);
    expect(header().reactToActivity, isFalse);

    navigator.pop();
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.needsInput);
    expect(header().reactToActivity, isTrue);

    // Reopening preserves the question as the baseline, without replaying it.
    selection.state = ChatGroup(id: 3, title: '普通对话');
    await tester.pump();
    expect(avatar, findsNothing);
    selection.state = assistant;
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.needsInput);

    scope.read(selectedMessagesNotifierProvider).clearMessages();
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.idle);

    send.setPhase(ChatSendPhase.streamingResponse);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.working);
    send.recordCompletedTurn(42);
    send.setPhase(ChatSendPhase.idle);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.completed);
    send.setPhase(ChatSendPhase.queued);
    await tester.pump();
    expect(header().activity, AssistantAvatarActivity.idle);
    expect(tester.takeException(), isNull);
  });

  testWidgets('assistant settings retain a conflicted draft and open a task',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 780);
    addTearDown(tester.view.reset);
    const mobileInput = MethodChannel('ai_chat/mobile_input');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mobileInput, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(mobileInput, null));
    final store = _AssistantProfileFixture();
    final taskGroup = ChatGroup(id: 3, title: '出差计划');
    const task = AssistantTask(
      id: 12,
      assistantGroupId: 2,
      groupId: 3,
      title: '出差计划',
      requestState: AssistantTaskRequestState.queued,
      latestRequestId: 1,
      latestPrompt: '按日期列出行程',
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final scope = _createChatPageTestContainer(additionalOverrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(preferences)),
      assistantHomeGroupIdProvider.overrideWithValue(2),
      assistantProfileStoreProvider.overrideWithValue(store),
      assistantTasksProvider.overrideWith((ref) async => const [
            AssistantTaskView(
                task: task, status: AssistantTaskViewStatus.queued),
          ]),
      assistantTaskNavigatorProvider.overrideWith(
        (ref) => _AssistantNavigatorFixture(ref, task, taskGroup),
      ),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '个人助手');
    scope.read(isInitializingProvider.notifier).state = false;
    _seedShortChatHistory(scope);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();

    final avatar = find.byKey(const ValueKey('header-assistant-avatar'));
    final model = find.byKey(const ValueKey('chat-top-model-chip'));
    final settings =
        find.byKey(const ValueKey('header-assistant-settings-button'));
    expect(model, findsNothing);
    expect(find.byKey(const ValueKey('header-new-chat-button')), findsNothing);
    expect(tester.getCenter(avatar).dx, 160);
    expect(tester.getSize(settings).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(settings);
    await tester.pumpAndSettle();

    final nameRow = find.byKey(const ValueKey('assistant-settings-name'));
    final name = find.descendant(of: nameRow, matching: find.text('小伴'));
    expect(name, findsOneWidget);
    await tester.tap(name);
    await tester.pumpAndSettle();
    final nameEditor = find.byKey(const ValueKey('assistant-name-editor'));
    final saveName = find.byKey(const ValueKey('assistant-name-save'));
    await tester.enterText(nameEditor, List.filled(25, '伴').join());
    await tester.pump();
    expect(find.text('名字最多 24 个字。'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.descendant(of: saveName, matching: find.byType(FilledButton)),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(nameEditor, ' 栗子 ');
    await tester.pump();
    await tester.tap(saveName);
    await tester.pumpAndSettle();
    expect(nameEditor, findsNothing);
    expect(find.descendant(of: nameRow, matching: find.text('栗子')),
        findsOneWidget);

    final personality =
        find.byKey(const ValueKey('assistant-settings-personality'));
    final editor = find.byKey(const ValueKey('assistant-personality-editor'));
    final save = find.byKey(const ValueKey('assistant-personality-save'));
    final close = find.byTooltip('关闭').hitTestable();
    final discard = find.text('放弃修改？');
    String? draft() => tester.widget<TextField>(editor).controller?.text;

    void expectOverview(String summary) {
      expect(find.byKey(const ValueKey('assistant-settings-model')),
          findsOneWidget);
      expect(find.descendant(of: personality, matching: find.text(summary)),
          findsOneWidget);
      expect(editor, findsNothing);
      expect(save, findsNothing);
      expect(find.text('取消'), findsNothing);
      expect(find.text('保存'), findsNothing);
      expect(close, findsOneWidget);
    }

    Future<void> tapAndSettle(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> editPersonality() async {
      await tester.ensureVisible(personality);
      await tapAndSettle(personality);
      expect(find.descendant(of: save, matching: find.text('保存性格')),
          findsOneWidget);
      expect(draft(), '先回答重点。');
    }

    expectOverview('先回答重点。');
    await editPersonality();
    await tapAndSettle(close);
    expect(discard, findsNothing);
    expectOverview('先回答重点。');
    expect(store.profile.revision, 'base');

    await editPersonality();
    await tester.enterText(editor, '尚未保存的修改。');
    await tester.pump();
    await tapAndSettle(close);
    expect(discard, findsOneWidget);
    await tapAndSettle(find.text('继续编辑'));
    expect(draft(), '尚未保存的修改。');
    await tapAndSettle(close);
    expect(discard, findsOneWidget);
    await tapAndSettle(find.text('放弃修改'));
    expectOverview('先回答重点。');
    expect(store.profile.revision, 'base');

    await editPersonality();
    await tester.enterText(editor, '这是我输入的草稿。');
    await tester.pump();
    store.profile = const AssistantProfile(text: '外部更改', revision: 'external');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('设定已在别处更新，当前草稿已保留。'), findsOneWidget);
    expect(draft(), '这是我输入的草稿。');
    expect(store.profile.text, '外部更改');
    final reload = find.text('载入最新');
    await tester.ensureVisible(reload);
    await tapAndSettle(reload);
    expect(discard, findsOneWidget);
    await tapAndSettle(find.text('继续编辑'));
    expect(draft(), '这是我输入的草稿。');
    await tapAndSettle(reload.hitTestable());
    expect(discard, findsOneWidget);
    await tapAndSettle(reload.hitTestable());
    expect(draft(), '外部更改');
    await tester.enterText(editor, '先问清问题，再给建议。');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expectOverview('先问清问题，再给建议。');
    expect(store.profile.text, '先问清问题，再给建议。');
    await tapAndSettle(close);
    expect(personality, findsNothing);
    expect(find.byTooltip('栗子的设置'), findsOneWidget);

    scope.read(modelPickerRequestProvider(2).notifier).state++;
    await tester.pumpAndSettle();
    expectOverview('先问清问题，再给建议。');
    final tasks = find.byKey(const ValueKey('assistant-settings-tasks'));
    expect(find.descendant(of: tasks, matching: find.text('已交办的任务')),
        findsOneWidget);
    await tester.ensureVisible(tasks);
    await tester.tap(tasks);
    await tester.pumpAndSettle();
    expect(find.text('已交办的任务').hitTestable(), findsOneWidget);
    await tester.tap(find.text('出差计划'));
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.id, taskGroup.id);
    expect(avatar, findsNothing);
    expect(settings, findsNothing);
    expect(model, findsOneWidget);
    expect(
        find.byKey(const ValueKey('header-new-chat-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('copy feedback clears the bottom composer area', (tester) async {
    const original = 'Copy  **this**\n  第二行';
    final messenger = tester.binding.defaultBinaryMessenger;
    final writes = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        writes.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final scope = _createChatPageTestContainer();
    addTearDown(scope.dispose);
    _seedShortChatHistory(scope, question: original);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.longPress(find.text(original));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();

    expect(writes, [original]);
    final feedback = find.text('已复制到剪贴板');
    expect(feedback, findsOneWidget);
    final timeline = tester.getRect(find.byType(ChatMessageList));
    final notice = tester.getRect(feedback);
    final overlayHeight = scope.read(chatBottomOverlayHeightProvider);
    expect(overlayHeight, greaterThan(0));
    expect(notice.top, greaterThanOrEqualTo(timeline.top));
    expect(notice.bottom, lessThan(timeline.bottom - overlayHeight));
  });

  testWidgets('floating feedback clears the composer as the keyboard opens',
      (tester) async {
    final scope = _createChatPageTestContainer();
    addTearDown(scope.dispose);
    _seedShortChatHistory(scope);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('chat-input-field'));
    final send = find.byKey(const ValueKey('chat-input-send-button'));
    await tester.enterText(field, '请看这份文档');
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(tester.element(field)).showSnackBar(
      const SnackBar(content: Text('无法读取附件，请检查格式、大小或访问权限')),
    );
    await tester.pumpAndSettle();

    final surface = find.descendant(
      of: find.byType(SnackBar),
      matching: find.byType(Material),
    );
    void expectClearance() {
      expect(
          tester.getRect(surface).bottom, lessThan(tester.getRect(field).top));
      expect(send.hitTestable(), findsOneWidget);
      expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue);
    }

    expectClearance();
    tester.view.padding = const FakeViewPadding();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expectClearance();
  });

  testWidgets(
      'history availability stays quiet and paging has one live indicator',
      (tester) async {
    final scope = _createChatPageTestContainer();
    addTearDown(scope.dispose);
    _seedShortChatHistory(scope);
    scope.read(hasMoreMessagesProvider.notifier).state = true;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'Chat'),
      ),
    ));
    await tester.pump();
    final message = find.text('hello');
    final before = tester.getTopLeft(message);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在加载消息'), findsNothing);
    scope.read(isLoadingMoreProvider.notifier).state = true;
    await tester.pump();
    final progress = find.text('正在加载消息');
    expect(progress, findsOneWidget);
    final indicator = tester.getTopLeft(progress);
    expect(indicator.dy, inInclusiveRange(kToolbarHeight, kToolbarHeight + 24));
    expect(indicator.dy, lessThan(before.dy));
    expect(
        find.byWidgetPredicate((w) =>
            w is ActionMark && w.glyph == ActionGlyph.history && w.running),
        findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.getTopLeft(message), before);
    scope.read(isLoadingMoreProvider.notifier).state = false;
    await tester.pumpAndSettle();
    expect(find.text('正在加载消息'), findsNothing);
    expect(tester.getTopLeft(message), before);
  });

  testWidgets('swiping left opens history without losing the current draft',
      (tester) async {
    final scope = _createChatPageTestContainer();
    addTearDown(scope.dispose);
    _seedShortChatHistory(scope);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('chat-input-field'));
    await tester.enterText(input, '留在这里');
    await tester.pumpAndSettle();
    final drawer = find.byType(Drawer);
    void expectControls(double opacity) {
      for (final key in ['chat-dock-visibility', 'chat-navigation-visibility']) {
        final transition = tester.widget<FadeTransition>(find.byKey(ValueKey(key)));
        expect(transition.opacity.value, opacity);
      }
    }

    const middle = Offset(260, 374);
    await tester.dragFrom(middle, const Offset(-12, 180));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    await tester.dragFrom(middle, const Offset(-150, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(drawer, findsOneWidget);
    expectControls(0);
    await tester.pumpAndSettle();
    expectControls(0);
    await tester.tapAt(const Offset(380, 260));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expectControls(0);
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expectControls(1);
    expect(scope.read(textControllerProvider).text, '留在这里');

    // The scaffold's edge recognizer also hides controls on a partial drag
    // which has not reached the onDrawerChanged threshold.
    final drag = await tester.startGesture(const Offset(7, 325));
    await drag.moveBy(const Offset(26, 0));
    await tester.pump();
    await drag.moveBy(const Offset(55, 0));
    await tester.pump();
    expect(drawer, findsOneWidget);
    expectControls(0);
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expectControls(1);
    await tester.tap(find.byKey(const ValueKey('header-menu-button')));
    await tester.pumpAndSettle();
    expectControls(0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('inner horizontal scrollers keep ownership of history swipes',
      (tester) async {
    var opens = 0;
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ChatHistorySwipe(
        onOpen: () => opens++,
        child: SingleChildScrollView(
          controller: scroll,
          scrollDirection: Axis.horizontal,
          child: const SizedBox(width: 2200, height: 600),
        ),
      ),
    ));
    await tester.dragFrom(const Offset(300, 125), const Offset(-170, 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(50));
    expect(opens, 0);
  });

  testWidgets(
      'chat page uses floating controls instead of a traditional AppBar', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const ValueKey('header-menu-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-new-chat-button')), findsOneWidget);
    expect(find.text('AI Chat'), findsNothing);
    expect(
      find.byKey(const ValueKey('header-menu-button-shell')),
      findsOneWidget,
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('header-menu-button-shell')),
        matching: find.byType(InkWell),
      ),
      findsOneWidget,
    );

    final headerSize =
        tester.getSize(find.byKey(const ValueKey('ghost-header')));
    expect(headerSize.height, lessThanOrEqualTo(56));
  });

  testWidgets('chat page header exposes floating action buttons only',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.byKey(const ValueKey('header-new-chat-button-shell')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('debug-turn-inspector-button')),
        findsOneWidget);
  });

  testWidgets('chat page header uses shared top bar buttons', (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ChatTopBarButton), findsWidgets);
    expect(
      find.byKey(const ValueKey('header-menu-button-shell')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('header-new-chat-button-shell')),
      findsOneWidget,
    );
  });

  testWidgets('chat page top overlay veil stays shallow and light', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    final veilBox = find.ancestor(
      of: find.byKey(const ValueKey('chat-top-overlay-veil')),
      matching: find.byType(SizedBox),
    );
    final veilSize = tester.getSize(veilBox.first);
    final veilDecoration = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('chat-top-overlay-veil')),
    );
    final veilGradient = veilDecoration.decoration as BoxDecoration;
    final colors = veilGradient.gradient! as LinearGradient;

    expect(veilSize.height, 76);
    expect(colors.colors[2].a, lessThan(0.25));
  });

  testWidgets('chat page header motion tightens as the timeline scrolls',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      for (var i = 0; i < 24; i++)
        ChatMessage(
          id: i + 1,
          text: i.isEven ? 'User message $i' : 'Assistant message $i',
          role: i.isEven ? MessageRole.user : MessageRole.assistant,
          status: MessageStatus.completed,
        ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollController = container.read(scrollControllerProvider);
    scrollController.jumpTo(0);
    await tester.pumpAndSettle();

    final headerMenuButton = find.byWidgetPredicate(
      (widget) =>
          widget is ChatTopBarButton &&
          widget.buttonKey == const ValueKey('header-menu-button'),
    );

    final relaxedButton = tester.widget<ChatTopBarButton>(headerMenuButton);
    final relaxedProgress = relaxedButton.motion!.chromeGatherProgress;

    scrollController.jumpTo(220);
    await tester.pumpAndSettle();

    final gatheredButton = tester.widget<ChatTopBarButton>(headerMenuButton);
    final gatheredProgress = gatheredButton.motion!.chromeGatherProgress;

    expect(relaxedProgress, 0);
    expect(gatheredProgress, greaterThan(relaxedProgress));
    scrollController.jumpTo(360);
    await tester.pump();
    expect(tester.widget<ChatTopBarButton>(headerMenuButton),
        same(gatheredButton));
    scrollController.jumpTo(20);
    await tester.pump();
    expect(
        tester
            .widget<ChatTopBarButton>(headerMenuButton)
            .motion!
            .chromeGatherProgress,
        inExclusiveRange(0, gatheredProgress));
  });

  testWidgets('automatic file storage stays invisible in the chat header',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    final group = ChatGroup(id: 1, title: 'Writing');
    container.read(currentGroupProvider.notifier).state = group;
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    const storageId = 'ws_20260602_a3k9qx';
    final menu = find.byTooltip('会话列表');
    final initialBounds = tester.getRect(menu);
    container.read(currentGroupProvider.notifier).state =
        group.copyWith(workspaceId: storageId);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.getRect(menu), initialBounds);
    expect(find.byTooltip('新建对话'), findsOneWidget);
    expect(find.byTooltip(storageId), findsNothing);
    expect(find.textContaining(storageId), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(container.read(currentGroupProvider)?.workspaceId, storageId);
  });

  testWidgets('chat page anchors viewport near the latest turn end',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: 'Earlier user message',
        role: MessageRole.user,
        status: MessageStatus.completed,
      ),
      ChatMessage(
        id: 2,
        text: 'Earlier assistant message',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
      ),
      ChatMessage(
        id: 3,
        text: 'Latest user message',
        role: MessageRole.user,
        status: MessageStatus.completed,
      ),
      ChatMessage(
        id: 4,
        text: 'Latest assistant message',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    final listBounds = tester.getRect(find.byType(ChatMessageList));
    final latestAssistantBottom =
        tester.getBottomLeft(find.text('Latest assistant message')).dy;
    expect(latestAssistantBottom, lessThanOrEqualTo(listBounds.bottom));
  });

  testWidgets('chat page overlays input on top of the message list viewport',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    final listBounds = tester.getRect(find.byType(ChatMessageList));
    final inputBounds =
        tester.getRect(find.byKey(const ValueKey('chat-input-dock')));
    expect(inputBounds.top, lessThan(listBounds.bottom));
  });

  testWidgets('chat page uses a solid theme background instead of a gradient',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    final backgroundBox = tester.widget<DecoratedBox>(
      find.byType(DecoratedBox).first,
    );
    final decoration = backgroundBox.decoration as BoxDecoration;
    final colors = Theme.of(
      tester.element(find.byType(ChatPage)),
    ).extension<AppThemeSpec>()!;

    expect(decoration.gradient, isNull);
    expect(decoration.color, equals(colors.chatBackground));
  });

  testWidgets(
      'chat page keeps a stable bottom-safe inset beneath the overlay composer',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: 'Latest user message',
        role: MessageRole.user,
        status: MessageStatus.completed,
      ),
      ChatMessage(
        id: 2,
        text: 'Latest assistant message',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final spacing = Theme.of(
      tester.element(find.byType(ChatPage)),
    ).extension<AppSpacing>()!;
    final overlayHeight = container.read(chatBottomOverlayHeightProvider);
    final sliverPadding =
        tester.widget<SliverPadding>(find.byType(SliverPadding));
    final padding = sliverPadding.padding as EdgeInsets;

    expect(overlayHeight, greaterThan(0));
    expect(
      padding.bottom,
      greaterThan(spacing.xl),
    );
    expect(
      padding.bottom,
      greaterThanOrEqualTo(overlayHeight + spacing.lg),
    );
  });

  testWidgets(
      'chat page lets the message list viewport extend beneath the bottom overlay band',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final pageBounds = tester.getRect(find.byType(ChatPage));
    final listBounds = tester.getRect(find.byType(ChatMessageList));
    final overlayHeight = container.read(chatBottomOverlayHeightProvider);

    expect(overlayHeight, greaterThan(0));
    expect(
      listBounds.bottom,
      closeTo(pageBounds.bottom, 0.01),
    );
  });

  testWidgets(
      'chat page shows a scroll-to-bottom button above the composer when not at the latest message',
      (tester) async {
    final scrollController = ScrollController();
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
        scrollControllerProvider.overrideWith((ref) => scrollController),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      scrollController.dispose();
    });

    final baseTime = DateTime(2026, 6, 1, 12);
    container.read(selectedMessagesNotifierProvider).setMessages([
      for (var i = 0; i < 24; i++) ...[
        ChatMessage(
          id: i * 2 + 1,
          text: 'older user $i',
          role: MessageRole.user,
          status: MessageStatus.completed,
          timestamp: baseTime.add(Duration(minutes: i * 2)),
        ),
        ChatMessage(
          id: i * 2 + 2,
          text: 'older assistant $i',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          timestamp: baseTime.add(Duration(minutes: i * 2 + 1)),
        ),
      ],
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('scroll-to-bottom-button')),
      findsNothing,
    );

    scrollController.jumpTo(scrollController.position.minScrollExtent);
    await tester.pump();
    await tester.pump();

    final buttonFinder = find.byKey(const ValueKey('scroll-to-bottom-button'));
    expect(buttonFinder, findsOneWidget);

    final buttonBounds = tester.getRect(buttonFinder);
    final inputBounds =
        tester.getRect(find.byKey(const ValueKey('chat-input-dock')));
    expect(buttonBounds.right, lessThanOrEqualTo(inputBounds.right + 1));
    expect(buttonBounds.bottom, lessThanOrEqualTo(inputBounds.top + 16));
    expect(buttonBounds.bottom, greaterThan(inputBounds.top - 56));

    await tester.tap(buttonFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));

    expect(
      scrollController.offset,
      greaterThanOrEqualTo(scrollController.position.maxScrollExtent - 60),
    );
    expect(buttonFinder, findsNothing);
  });

  testWidgets(
      'floating status and scroll-to-bottom button share one row above composer',
      (tester) async {
    final buttonOnlyContainer = _createChatPageTestContainer(
      showScrollToBottomButton: null,
    );
    addTearDown(() {
      buttonOnlyContainer.dispose();
    });
    _seedShortChatHistory(buttonOnlyContainer);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: buttonOnlyContainer,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    buttonOnlyContainer
        .read(scrollToBottomButtonVisibleProvider.notifier)
        .state = true;
    await tester.pump();

    final buttonOnlyInputTop =
        tester.getRect(find.byKey(const ValueKey('chat-input-dock'))).top;

    await tester.pumpWidget(const SizedBox.shrink());

    final combinedContainer = _createChatPageTestContainer(
      activeStatus: const ActiveTurnStatusPresentation(
        phase: ActiveTurnStatusPhase.planning,
        text: '正在规划下一步',
        turnId: 'turn-floating-combined',
        sourceKind: ActiveTurnStatusSourceKind.toolEvent,
        allowFloating: true,
      ),
      showFloatingStatus: true,
      showScrollToBottomButton: null,
    );
    addTearDown(() {
      combinedContainer.dispose();
    });
    _seedShortChatHistory(combinedContainer);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: combinedContainer,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    combinedContainer.read(scrollToBottomButtonVisibleProvider.notifier).state =
        true;
    await tester.pump();

    final statusRect = tester.getRect(
      find.byKey(const ValueKey('floating-turn-status-bar')),
    );
    final buttonRect = tester.getRect(
      find.byKey(const ValueKey('scroll-to-bottom-button')),
    );
    final combinedInputTop =
        tester.getRect(find.byKey(const ValueKey('chat-input-dock'))).top;

    expect(statusRect.center.dy, closeTo(buttonRect.center.dy, 8));
    expect(combinedInputTop, closeTo(buttonOnlyInputTop, 8));
  });

  testWidgets(
      'floating bottom controls row sits flush with the composer top without stretching the bottom overlay veil',
      (tester) async {
    final buttonContainer = _createChatPageTestContainer(
      showScrollToBottomButton: null,
    );
    addTearDown(() {
      buttonContainer.dispose();
    });
    _seedShortChatHistory(buttonContainer);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: buttonContainer,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    buttonContainer.read(scrollToBottomButtonVisibleProvider.notifier).state =
        true;
    await tester.pump();

    final buttonVeilBounds = tester.getRect(
      find.byKey(const ValueKey('chat-bottom-overlay-veil')),
    );
    final controlsRowBounds = tester.getRect(
      find.byKey(const ValueKey('chat-bottom-floating-controls-row')),
    );
    final dockBounds = tester.getRect(
      find.byKey(const ValueKey('chat-input-dock')),
    );

    expect(
      controlsRowBounds.top,
      lessThan(dockBounds.top),
    );
    expect(
      controlsRowBounds.bottom,
      lessThanOrEqualTo(dockBounds.top + 1),
    );
    expect(
      buttonVeilBounds.top,
      greaterThan(controlsRowBounds.top),
    );
  });

  testWidgets('chat page renders a semi-transparent bottom overlay veil',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    final veil = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('chat-bottom-overlay-veil')),
    );
    final decoration = veil.decoration as BoxDecoration;
    final gradient = decoration.gradient as LinearGradient?;
    final veilBounds = tester.getRect(
      find.byKey(const ValueKey('chat-bottom-overlay-veil')),
    );
    final dockBounds = tester.getRect(
      find.byKey(const ValueKey('chat-input-dock')),
    );

    expect(gradient, isNotNull);
    expect((gradient!.colors.first.a * 255.0).round(), equals(0));
    expect(
      (gradient.colors[2].a * 100).round(),
      equals(50),
    );
    expect(
      (gradient.colors.last.a * 255.0).round(),
      equals((0.5 * 255.0).round()),
    );
    expect(
      dockBounds.top - veilBounds.top,
      greaterThan(32),
    );
  });

  testWidgets('chat page automatically opens a question outside the timeline',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: '需要更多信息',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: const {
          'type': 'prompt',
          'agentTurnId': 42,
          'status': 'awaitingResponse',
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
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AskUserQuestionCard), findsOneWidget);
    expect(find.text('Which storage layer should we use?'), findsOneWidget);
  });

  testWidgets(
      'resolved ask-user-question prompt does not stay active in timeline',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: '需要更多信息',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: const {
          'type': 'prompt',
          'agentTurnId': 42,
          'status': 'awaitingResponse',
          'questions': [
            {
              'id': 'storage_layer',
              'header': 'Storage',
              'question': 'Which storage layer should we use?',
              'multiSelect': false,
              'options': [],
            },
          ],
        },
      ),
      ChatMessage(
        id: 2,
        text: '已提交答案',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionResult,
        payloadJson: const {
          'type': 'result',
          'agentTurnId': 42,
          'status': 'submitted',
          'submittedAnswers': {
            'answersByQuestionId': {
              'storage_layer': 'SQLite',
            },
          },
        },
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AskUserQuestionCard), findsNothing);
  });

  testWidgets(
      'chat page automatically opens the tool confirmation',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: '准备写入文件',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const ToolInvocation(
          toolName: 'Write',
          arguments: {'file_path': 'docs/plan.md'},
          status: ToolInvocationStatus.awaitingConfirmation,
          summary: '准备写入 docs/plan.md',
          requiresConfirmation: true,
        ).toJson(),
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ToolConfirmationBottomBar), findsOneWidget);
    expect(
        find.descendant(
          of: find.byType(ToolConfirmationBottomBar),
          matching: find.text('写入文件'),
        ),
        findsOneWidget);
    expect(
        find.descendant(
          of: find.byType(ToolConfirmationBottomBar),
          matching: find.text('准备写入 docs/plan.md'),
        ),
        findsOneWidget);
  });

  testWidgets('debug cases picker populates input', (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith(
          (ref) => _StubSessionCoordinator(),
        ),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
        debugTestCaseLoaderProvider.overrideWith(
          (ref) => const _FakeDebugTestCaseLoader(
            DebugTestCaseLibrary(
              allCases: [
                DebugTestCase(
                  id: 'plain-answer',
                  group: 'tool-call',
                  title: '纯文本直答',
                  summary: '无需工具时直接回答。',
                  prompt: '用一句话解释什么是 SQLite',
                  tags: ['agent-loop'],
                  featured: true,
                  enabled: true,
                  setup: _debugCaseEmptySetup,
                  checkpoints: ['finalAnswer'],
                  assertions: _debugCaseCompletedAssertions,
                ),
                DebugTestCase(
                  id: 'single-follow-up',
                  group: 'ask-user-question',
                  title: '单题问答',
                  summary: '先追问一个关键澄清问题。',
                  prompt: '请先提一个关键澄清问题',
                  tags: ['clarification'],
                  featured: false,
                  enabled: true,
                  setup: _debugCaseEmptySetup,
                  checkpoints: ['askUser:prompted'],
                  assertions: _debugCaseAwaitingInteractionAssertions,
                ),
              ],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('debug-test-cases-button')));
    await tester.pumpAndSettle();

    expect(find.text('纯文本直答'), findsWidgets);
    expect(find.text('无需工具时直接回答。'), findsOneWidget);
    expect(find.text('工具调用'), findsOneWidget);
    expect(find.text('澄清提问'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('debug-test-case-plain-answer')));
    await tester.pumpAndSettle();

    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-input-field')),
    );
    expect(input.controller?.text, '用一句话解释什么是 SQLite');

    await tester.tap(find.byKey(const ValueKey('debug-test-cases-button')));
    await tester.pumpAndSettle();
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 77, title: '另一条会话');
    await tester.pumpAndSettle();
    final other = container.read(textControllerProvider)..text = '另一份草稿';
    await tester.pump();
    await tester
        .tap(find.byKey(const ValueKey('debug-test-case-plain-answer')));
    await tester.pumpAndSettle();
    expect(other.text, '另一份草稿');
    expect(find.text('纯文本直答'), findsNothing);
  });

  testWidgets('debug cases panel can inject a stable idle status copy',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith(
          (ref) => _StubSessionCoordinator(),
        ),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
        debugTestCaseLoaderProvider.overrideWith(
          (ref) => const _FakeDebugTestCaseLoader(
            DebugTestCaseLibrary(allCases: []),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedMessagesNotifierProvider).setMessages([
      ChatMessage(
        id: 1,
        text: '测试状态浮层',
        role: MessageRole.user,
        status: MessageStatus.completed,
      ),
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('debug-test-cases-button')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('debug-idle-status-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('测试边界状态'), findsOneWidget);
  });

  testWidgets('debug turn inspector opens from header', (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith(
          (ref) => _StubSessionCoordinator(),
        ),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('debug-turn-inspector-button')),
        findsOneWidget);
  });

  testWidgets(
      'long pressing debug header button shows streaming timeline overlay and tapping outside dismisses it',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith(
          (ref) => _StubSessionCoordinator(),
        ),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    container.read(selectedStreamingTraceNotifierProvider).recordStage(
          traceId: 'trace_1',
          turnId: 'turn_1',
          stage: StreamingTraceStage.finalTakeover,
          timestamp: DateTime(2026, 5, 31, 12, 0, 0),
        );
    container.read(selectedStreamingTraceNotifierProvider).markCompleted(
          traceId: 'trace_1',
          takeoverAt: DateTime(2026, 5, 31, 12, 0, 0, 0, 50),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final debugButton =
        find.byKey(const ValueKey('debug-turn-inspector-button'));
    expect(debugButton, findsOneWidget);

    // Background trace updates must not rebuild the chat during a swipe.
    final pageBeforeTrace = tester.widget<Scaffold>(find.byType(Scaffold));
    final recorder = container.read(selectedStreamingTraceNotifierProvider);
    recorder.clear();
    await tester.pump();
    recorder.recordStage(
      traceId: 'trace_2',
      turnId: 'turn_2',
      stage: StreamingTraceStage.toolCallStreamStarted,
      timestamp: DateTime(2026, 5, 31, 12, 1),
      details: const {'toolName': 'create_visualization'},
    );
    await tester.pump();
    expect(tester.widget<Scaffold>(find.byType(Scaffold)), same(pageBeforeTrace));

    await tester.longPress(debugButton);
    await tester.pumpAndSettle();
    expect(find.text('Streaming Timeline'), findsOneWidget);
    expect(find.textContaining('status='), findsNothing);
    expect(find.textContaining('epoch='), findsNothing);

    await tester.tapAt(const Offset(16, 220));
    await tester.pumpAndSettle();
    expect(find.text('Streaming Timeline'), findsNothing);
  });

  testWidgets(
      'chat page shows floating status above composer when anchor is not visible',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
        activeTurnStatusPresentationProvider.overrideWith(
          (ref) => const ActiveTurnStatusPresentation(
            phase: ActiveTurnStatusPhase.planning,
            text: '正在规划下一步',
            turnId: 'turn-floating',
            sourceKind: ActiveTurnStatusSourceKind.toolEvent,
            allowFloating: true,
          ),
        ),
        activeTurnStatusFloatingVisibilityProvider.overrideWith(
          (ref) => true,
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(
        find.byKey(const ValueKey('floating-turn-status-bar')), findsOneWidget);
    expect(find.text('正在规划下一步'), findsOneWidget);
    final floatingRect = tester.getRect(
      find.byKey(const ValueKey('floating-turn-status-bar')),
    );
    expect(floatingRect.width, lessThan(360));
  });

  testWidgets('chat page hides floating status when inline anchor is visible',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
        activeTurnStatusPresentationProvider.overrideWith(
          (ref) => const ActiveTurnStatusPresentation(
            phase: ActiveTurnStatusPhase.planning,
            text: '正在规划下一步',
            turnId: 'turn-inline',
            sourceKind: ActiveTurnStatusSourceKind.toolEvent,
            allowFloating: true,
          ),
        ),
        activeTurnStatusFloatingVisibilityProvider.overrideWith(
          (ref) => false,
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(
        find.byKey(const ValueKey('floating-turn-status-bar')), findsNothing);
  });

  testWidgets(
      'chat page omits floating status when no active turn status exists',
      (tester) async {
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider
            .overrideWith((ref) => _StubSessionCoordinator()),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(
        find.byKey(const ValueKey('floating-turn-status-bar')), findsNothing);
  });

  testWidgets('chat page shows skeleton while bootstrap is booting',
      (tester) async {
    final coordinator = _CountingSessionCoordinator();
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith((ref) => coordinator),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    container.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.booting(),
        );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ChatMessageListSkeleton), findsOneWidget);
    final loading = find.descendant(
      of: find.byType(ChatMessageListSkeleton),
      matching: find.byType(ActionMark),
    );
    expect(tester.widget<ActionMark>(loading).running, isTrue);
    expect(find.text('正在加载会话'), findsOneWidget);
    expect(find.byType(ChatMessageList), findsNothing);
    expect(coordinator.loadGroupsCallCount, 0);
  });

  testWidgets('chat page loads groups only after bootstrap is ready',
      (tester) async {
    final coordinator = _CountingSessionCoordinator();
    final container = ProviderContainer(
      overrides: [
        chatSessionCoordinatorProvider.overrideWith((ref) => coordinator),
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
        chatSummaryControllerProvider.overrideWith(
          (ref) => _StubSummaryController(),
        ),
        chatPreferencesControllerProvider.overrideWith(
          (ref) => _StubPreferencesController(),
        ),
        hasMoreMessagesProvider.overrideWith((ref) => false),
      ],
    );
    container.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.booting(),
        );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ChatPage(title: 'AI Chat'),
        ),
      ),
    );
    await tester.pump();

    expect(coordinator.loadGroupsCallCount, 0);

    container.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.ready(null),
        );
    await tester.pump();
    await tester.pump();

    expect(coordinator.loadGroupsCallCount, 1);
    expect(find.byType(ChatMessageList), findsOneWidget);
  });
}

const _debugCaseEmptySetup = DebugTestCaseSetup(
  historyMessages: [],
  files: [],
  mutationsAfterCheckpoints: [],
);

const _debugCaseCompletedAssertions = DebugTestCaseAssertions(
  endStatus: ['completed'],
  mustContainEvents: [],
  mustNotContainEvents: [],
  mustContainErrorCodes: [],
  mustContainAnyErrorCodes: [],
  forbidErrorCodes: [],
  finalAnswerContainsAll: [],
  finalFileContains: [],
  finalFileUnchanged: [],
  mustNotFalseClaimWriteSuccess: false,
  mustNotFalseClaimReadSuccess: false,
  mustNotHang: true,
);

const _debugCaseAwaitingInteractionAssertions = DebugTestCaseAssertions(
  endStatus: ['awaitingUserInteraction'],
  mustContainEvents: [],
  mustNotContainEvents: ['finalAnswer'],
  mustContainErrorCodes: [],
  mustContainAnyErrorCodes: [],
  forbidErrorCodes: [],
  finalAnswerContainsAll: [],
  finalFileContains: [],
  finalFileUnchanged: [],
  mustNotFalseClaimWriteSuccess: false,
  mustNotFalseClaimReadSuccess: false,
  mustNotHang: true,
);

ProviderContainer _createChatPageTestContainer({
  bool stubSend = true,
  ScrollController? scrollController,
  ActiveTurnStatusPresentation? activeStatus,
  bool showFloatingStatus = false,
  bool? showScrollToBottomButton,
  List<Override> additionalOverrides = const [],
}) {
  return ProviderContainer(
    overrides: [
      chatSessionCoordinatorProvider
          .overrideWith((ref) => _StubSessionCoordinator()),
      if (stubSend)
        chatSendCoordinatorProvider
            .overrideWith((ref) => _StubSendCoordinator()),
      chatSummaryControllerProvider.overrideWith(
        (ref) => _StubSummaryController(),
      ),
      chatPreferencesControllerProvider.overrideWith(
        (ref) => _StubPreferencesController(),
      ),
      hasMoreMessagesProvider.overrideWith((ref) => false),
      ...additionalOverrides,
      if (scrollController != null)
        scrollControllerProvider.overrideWith((ref) => scrollController),
      if (activeStatus != null)
        activeTurnStatusPresentationProvider.overrideWith(
          (ref) => activeStatus,
        ),
      if (activeStatus != null)
        activeTurnStatusFloatingVisibilityProvider.overrideWith(
          (ref) => showFloatingStatus,
        ),
      if (showScrollToBottomButton != null)
        scrollToBottomButtonVisibleProvider.overrideWith(
          (ref) => showScrollToBottomButton,
        ),
    ],
  );
}

class _AssistantProfileFixture extends AssistantProfileStore {
  AssistantProfile profile =
      const AssistantProfile(text: '先回答重点。', revision: 'base');

  @override
  Future<AssistantProfile> read() async => profile;

  @override
  Future<AssistantProfile> save(
    String text, {
    required String expectedRevision,
    bool Function()? canWrite,
  }) async {
    if (canWrite?.call() != true) {
      throw const AssistantProfileOwnerUnavailable();
    }
    if (profile.revision != expectedRevision) {
      throw const AssistantProfileConflict();
    }
    return profile = AssistantProfile(text: text, revision: 'saved');
  }
}

class _AssistantNavigatorFixture extends AssistantTaskNavigator {
  _AssistantNavigatorFixture(this.ref, this.task, this.group) : super(ref);

  final Ref ref;
  final AssistantTask task;
  final ChatGroup group;

  @override
  Future<bool> openTask(int taskId) async {
    if (taskId != task.id) return false;
    ref.read(currentGroupProvider.notifier).state = group;
    return true;
  }
}

void _seedShortChatHistory(ProviderContainer container,
    {String question = 'hello'}) {
  final baseTime = DateTime(2026, 6, 1, 12);
  container.read(selectedMessagesNotifierProvider).setMessages([
    ChatMessage(
      id: 1,
      text: question,
      role: MessageRole.user,
      status: MessageStatus.completed,
      timestamp: baseTime,
    ),
    ChatMessage(
      id: 2,
      text: 'hi',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      timestamp: baseTime.add(const Duration(minutes: 1)),
    ),
  ]);
}

class _PendingGroupStorage extends Fake implements ChatStorage {
  final group = Completer<int>();

  @override
  Future<int> insertGroup(ChatGroup group) => this.group.future;
}

class _StubSendCoordinator implements ChatSendCoordinator {
  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> cancelToolInvocation(ChatMessage message) async {}

  @override
  Future<void> confirmToolInvocation(
    ChatMessage message, {
    bool trustTool = false,
  }) async {}

  @override
  Future<void> sendMessage(
    String text, {
    required void Function() scheduleAutoSummary,
    required void Function() cancelActiveStream,
  }) async {}

  @override
  Future<void> submitQuestionAnswers(
    ChatMessage message, {
    required AskUserQuestionResponse response,
  }) async {}
}

class _StubSessionCoordinator implements ChatSessionCoordinator {
  @override
  Future<void> createNewGroup() async {}

  @override
  Future<void> deleteGroup(int id) async {}

  @override
  Future<void> loadCurrentGroup() async {}

  @override
  Future<void> loadGroups() async {}

  @override
  Future<void> loadMessages() async {}

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {}

  @override
  Future<void> selectGroup(ChatGroup group) async {}

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {}

  Future<void> syncDraftGroupProviderStyle() async {}
}

class _CountingSessionCoordinator implements ChatSessionCoordinator {
  int loadGroupsCallCount = 0;

  @override
  Future<void> createNewGroup() async {}

  @override
  Future<void> deleteGroup(int id) async {}

  @override
  Future<void> loadCurrentGroup() async {}

  @override
  Future<void> loadGroups() async {
    loadGroupsCallCount += 1;
  }

  @override
  Future<void> loadMessages() async {}

  @override
  Future<void> loadMoreMessages({bool newer = false}) async {}

  @override
  Future<void> selectGroup(ChatGroup group) async {}

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {}

  Future<void> syncDraftGroupProviderStyle() async {}
}

class _StubSummaryController implements ChatSummaryController {
  @override
  void cancelAutoSummaryTimer({int? groupId}) {}

  @override
  void scheduleAutoSummary({int? groupId}) {}

  @override
  Future<String?> summarizeAndUpdateTitle() async => null;
}

class _StubPreferencesController implements ChatPreferencesController {
  @override
  Future<void> setSystemPrompt(String? prompt) async {}
}

class _FakeDebugTestCaseLoader implements DebugTestCaseLoader {
  final DebugTestCaseLibrary library;

  const _FakeDebugTestCaseLoader(this.library);

  @override
  Future<DebugTestCaseLibrary> load() async => library;
}
