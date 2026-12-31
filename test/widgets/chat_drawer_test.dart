import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/pages/artifact_library_page.dart';
import 'package:ai_chat/providers/chat_history_providers.dart';
import 'package:ai_chat/providers/chat_list_placement_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('conversation list', () {
    Future<ProviderContainer> pumpGroups(
      WidgetTester tester, {
      bool navigate = false,
      double? textScale,
    }) async {
      final scope = ProviderContainer(overrides: [
        if (navigate)
          chatSessionCoordinatorProvider
              .overrideWith((ref) => _StubSessionCoordinator(onSelect: (group) {
                    ref.read(currentGroupProvider.notifier).state = group;
                  })),
        chatHistorySearchProvider.overrideWith((ref, query) async {
          await Future<void>.delayed(const Duration(seconds: 1));
          return [];
        }),
      ]);
      addTearDown(scope.dispose);
      final groups = [
        ChatGroup(id: 1, title: 'Calendar'),
        ChatGroup(id: 2, title: '行程'),
        ChatGroup(id: 3, title: 'Notes'),
      ];
      scope.read(groupsProvider.notifier).setGroups(groups);
      scope.read(currentGroupProvider.notifier).state = groups.first;
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: textScale == null
              ? null
              : (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: child!,
                  ),
          home: const Scaffold(body: ChatDrawer()),
        ),
      ));
      return scope;
    }

    testWidgets(
        'task filters open owning chats and only read a selected result',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.reset);
      final scope = await pumpGroups(tester, navigate: true);
      final phase = scope.read(chatSendStateForGroupProvider(2).notifier);
      final awaiting = scope.read(chatSendStateForGroupProvider(3).notifier);
      phase.setPhase(ChatSendPhase.queued);
      awaiting.setPhase(ChatSendPhase.awaitingConfirmation);
      await scope
          .read(chatListPlacementProvider.notifier)
          .move(3, ChatPlacement.archived);
      final delivered = ChatMessage(
        id: 12,
        text: '新的最终答复',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        payloadJson: const {'isFinalAnswer': true},
      );
      scope.read(messagesForGroupProvider(2).notifier).addMessage(delivered);
      scope.read(chatReadingPositionProvider).noteDeliveredResult(2, delivered);
      await tester.pump();

      Future<void> filter(String name) async {
        final button = find.byKey(const ValueKey('drawer-task-filter'));
        final target = tester.getRect(button);
        expect(target.height, greaterThanOrEqualTo(44));
        expect(target.width, greaterThanOrEqualTo(44));
        await tester.tapAt(Offset(target.left + 3, target.center.dy));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .getRect(find.byKey(const ValueKey('drawer-task-option-recent')))
              .top,
          greaterThanOrEqualTo(target.bottom),
        );
        await tester.tap(find.byKey(ValueKey('drawer-task-option-$name')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      await filter('pending');
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('行程'), findsNothing);
      expect(find.text('Calendar'), findsNothing);
      await tester.tap(find.text('Notes'));
      await tester.pump();
      expect(scope.read(currentGroupProvider)?.id, 3);
      expect(scope.read(chatSendStateForGroupProvider(3)).phase,
          ChatSendPhase.awaitingConfirmation);
      expect(scope.read(unreadConversationResultIdProvider(2)), 12);

      await filter('running');
      expect(find.text('行程'), findsOneWidget);
      expect(find.text('Notes'), findsNothing);
      await filter('newResult');
      expect(find.text('行程'), findsOneWidget);
      expect(find.byTooltip('有新结果'), findsOneWidget);
      expect(scope.read(unreadConversationResultIdProvider(2)), 12);
      await tester.tap(find.text('行程'));
      await tester.pump();
      expect(scope.read(currentGroupProvider)?.id, 2);
      expect(scope.read(chatHistoryTargetProvider)?.messageId, 12);
      expect(scope.read(chatHistoryTargetProvider)?.ready, isTrue);
      expect(scope.read(unreadConversationResultIdProvider(2)), isNull);
      expect(find.text('暂无新结果'), findsOneWidget);
      expect(scope.read(chatSendStateForGroupProvider(2)).phase,
          ChatSendPhase.queued);
      expect(tester.takeException(), isNull);
    });

    testWidgets('drawer task filter keeps its selection on both dismissals',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.reset);
      final scope = await pumpGroups(tester, textScale: 2);
      scope
          .read(chatSendStateForGroupProvider(3).notifier)
          .setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();

      final trigger = find.byKey(const ValueKey('drawer-task-filter'));
      Finder option(String name) =>
          find.byKey(ValueKey('drawer-task-option-$name'));
      final recent = option('recent');
      final pending = option('pending');

      Future<void> openMenu() async {
        final anchor = tester.getRect(trigger);
        await tester.tapAt(Offset(anchor.left + 3, anchor.center.dy));
        await tester.pumpAndSettle();
        expect(tester.getRect(recent).top, greaterThanOrEqualTo(anchor.bottom));
        expect(
            tester.getRect(option('newResult')).bottom, lessThanOrEqualTo(700));
      }

      void expectSelection(Finder row, String labelText) {
        final label = find.descendant(of: row, matching: find.text(labelText));
        final leading = find.descendant(
          of: row,
          matching: find.byWidgetPredicate((widget) =>
              widget is Icon &&
              widget.icon != null &&
              widget.icon != LucideIcons.check),
        );
        final check = find.descendant(
            of: row, matching: find.byIcon(LucideIcons.check));
        expect(tester.getRect(leading).right,
            lessThanOrEqualTo(tester.getRect(label).left));
        expect(tester.getRect(check).left,
            greaterThanOrEqualTo(tester.getRect(label).right));
        expect(tester.getSemantics(row).flagsCollection.isSelected, isTrue);
        expect(find.byIcon(LucideIcons.check), findsOneWidget);
      }

      await openMenu();
      expectSelection(recent, '最近');
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(recent, findsNothing);
      expect(find.text('Calendar'), findsOneWidget);

      await openMenu();
      expectSelection(recent, '最近');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(pending, findsNothing);
      expect(find.text('Calendar'), findsOneWidget);
      expect(scope.read(currentGroupProvider)?.id, 1);

      await openMenu();
      await tester.tap(pending);
      await tester.pumpAndSettle();
      expect(find.text('Calendar'), findsNothing);
      expect(find.text('Notes'), findsOneWidget);
      expect(scope.read(currentGroupProvider)?.id, 1);
      expect(scope.read(chatSendStateForGroupProvider(3)).phase,
          ChatSendPhase.awaitingConfirmation);

      await openMenu();
      expectSelection(pending, '待我处理 · 1');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Calendar'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the selected draft precedes saved conversations only once',
        (tester) async {
      final scope = await pumpGroups(tester);
      final selection = scope.read(currentGroupProvider.notifier);
      final saved = selection.state!;
      final savedGroups = scope.read(groupsProvider);
      selection.state = ChatGroup(title: 'Unsent question');
      await tester.pumpAndSettle();
      final draft = find.text('Unsent question');
      expect(draft, findsOneWidget);
      expect(tester.getSemantics(draft), containsSemantics(isSelected: true));
      for (final group in savedGroups) {
        final title = find.text(group.title);
        expect(
            tester.getTopLeft(draft).dy, lessThan(tester.getTopLeft(title).dy));
        expect(
            tester.getSemantics(title), containsSemantics(isSelected: false));
      }
      selection.state = saved;
      await tester.pumpAndSettle();
      expect(draft, findsNothing);
      expect(tester.getSemantics(find.text(saved.title)),
          containsSemantics(isSelected: true));
    });

    testWidgets(
        'activity follows each conversation and clears after completion',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final scope = await pumpGroups(tester);
      final first = scope.read(chatSendStateForGroupProvider(1).notifier);
      final second = scope.read(chatSendStateForGroupProvider(2).notifier);
      final third = scope.read(chatSendStateForGroupProvider(3).notifier);
      first.setPhase(ChatSendPhase.streamingResponse);
      second.setPhase(ChatSendPhase.queued);
      third.setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();
      Finder status(String title, String text) => find.descendant(
          of: find.widgetWithText(ListTile, title),
          matching: find.byTooltip(text));
      Finder activity(String title) => find.descendant(
          of: find.widgetWithText(ListTile, title),
          matching: find.byType(ActionMark));
      expect(status('Calendar', '生成中'), findsOneWidget);
      expect(status('行程', '排队中'), findsOneWidget);
      expect(status('Notes', '待确认 · 1'), findsOneWidget);
      expect(tester.widget<ActionMark>(activity('Calendar')).glyph,
          ActionGlyph.thinking);
      expect(tester.widget<ActionMark>(activity('Calendar')).running, isTrue);
      expect(tester.widget<ActionMark>(activity('行程')).running, isFalse);
      expect(activity('Notes'), findsNothing);
      first.update(phase: ChatSendPhase.idle, statusText: '过期进度');
      second.setPhase(ChatSendPhase.executingTool);
      await tester.pump();
      expect(find.byTooltip('生成中'), findsNothing);
      expect(find.text('过期进度'), findsNothing);
      expect(status('行程', '执行中'), findsOneWidget);
      expect(status('Notes', '待确认 · 1'), findsOneWidget);
      expect(activity('Calendar'), findsNothing);
      expect(
          tester.widget<ActionMark>(activity('行程')).glyph, ActionGlyph.process);
      expect(tester.widget<ActionMark>(activity('行程')).running, isTrue);
      second.setPhase(ChatSendPhase.preparing);
      await tester.pump();
      expect(tester.widget<ActionMark>(activity('行程')).running, isTrue);
    });

    testWidgets('the running mark and a combined decision count can coexist',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final scope = await pumpGroups(tester);
      final phase = scope.read(chatSendStateForGroupProvider(1).notifier);
      final requests = scope
          .read(chatBackendPendingInteractionsForSessionProvider(1).notifier);
      phase.setPhase(ChatSendPhase.streamingResponse);
      requests.state = const [
        ChatBackendPendingInteraction(
          reference: ChatBackendInteractionReference(
            backendId: 'remote',
            executionId: 'r',
            interactionId: 'q',
            kind: 'question',
          ),
          title: '可选项',
          prompt: '',
          questions: [
            ChatBackendQuestion(id: 'one', prompt: '问题一'),
            ChatBackendQuestion(id: 'two', prompt: '问题二'),
          ],
        ),
        ChatBackendPendingInteraction(
          reference: ChatBackendInteractionReference(
            backendId: 'remote',
            executionId: 'r',
            interactionId: 'a',
            kind: 'permission',
          ),
          title: '授权',
          prompt: '需要确认',
        ),
      ];
      await tester.pump();
      expect(find.byTooltip('生成中'), findsOneWidget);
      expect(find.text('生成中'), findsNothing);
      expect(find.byTooltip('待回答 · 3'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      final question = find.byIcon(LucideIcons.circleHelp);
      final spec = AppThemeSpec.of(tester.element(question));
      expect(tester.widget<Icon>(question).color, spec.workflowWarning);
      expect(spec.workflowWarning, isNot(spec.workflowRunning));
      phase.setPhase(ChatSendPhase.awaitingConfirmation);
      await tester.pump();
      expect(find.byType(ActionMark), findsNothing);
      expect(find.byTooltip('待回答 · 3'), findsOneWidget);
      requests.state = [];
      phase.setPhase(ChatSendPhase.idle);
      await tester.pump();
      expect(question, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an old question or failure cannot label a later turn',
        (tester) async {
      final scope = await pumpGroups(tester);
      final messages = scope.read(messagesForGroupProvider(2).notifier);
      final question = ChatMessage(
        id: 1,
        role: MessageRole.assistant,
        text: '选择日期',
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: {'agentTurnId': 2},
      );
      messages.addMessage(question);
      await tester.pump();
      expect(find.byTooltip('待回答'), findsOneWidget);
      expect(find.byType(ActionMark), findsNothing);
      messages.replaceMessage(question.copyWith(
          contentType: MessageContentType.askUserQuestionResult,
          payloadJson: {'agentTurnId': 2, 'status': 'submitted'}));
      await tester.pump();
      expect(find.byTooltip('待回答'), findsNothing);
      messages.addMessage(ChatMessage(
          id: 2,
          role: MessageRole.assistant,
          text: '失败原因',
          status: MessageStatus.failed));
      await tester.pump();
      expect(find.byTooltip('失败'), findsOneWidget);
      messages
          .addMessage(ChatMessage(id: 3, role: MessageRole.user, text: '下一轮'));
      await tester.pump();
      expect(find.byTooltip('失败'), findsNothing);
    });

    testWidgets('conversations expose their titles without storage controls',
        (tester) async {
      final scope = await pumpGroups(tester);
      expect(find.text('工作区'), findsNothing);

      const storageId = 'ws_20260602_a3k9qx';
      final groups = scope.read(groupsProvider);
      final bound = groups.last.copyWith(workspaceId: storageId);
      scope.read(groupsProvider.notifier).setGroups([
        ...groups.take(groups.length - 1),
        bound,
      ]);
      scope.read(currentGroupProvider.notifier).state = bound;
      await tester.pump();

      expect(find.text(bound.title), findsOneWidget);
      expect(find.byTooltip('对话文件'), findsNothing);
      expect(find.text('工作区'), findsNothing);
      expect(find.textContaining(storageId), findsNothing);
      expect(find.byTooltip(storageId), findsNothing);
      expect(scope.read(currentGroupProvider)?.workspaceId, storageId);
    });

    testWidgets('title search expands on demand and filters locally without changing selection',
        (tester) async {
      final scope = await pumpGroups(tester);
      final search = find.byKey(const ValueKey('chat-drawer-search'));
      expect(search, findsNothing);
      await tester.tap(find.byKey(const ValueKey('drawer-search-button')));
      await tester.pumpAndSettle();
      expect(search, findsOneWidget);
      await tester.enterText(search, '  NOTE ');
      await tester.pump();
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Calendar'), findsNothing);
      expect(scope.read(currentGroupProvider)?.id, 1);
      await tester.enterText(search, '没有此标题');
      await tester.pump();
      expect(find.text('正在搜索本地消息…'), findsOneWidget);
      expect(find.text('没有匹配的对话'), findsNothing);
      final searching = find.byWidgetPredicate((w) =>
          w is ActionMark && w.glyph == ActionGlyph.history && w.running);
      expect(searching, findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(searching, findsNothing);
      expect(find.text('没有匹配的对话'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pump();
      expect(find.text('Calendar'), findsOneWidget);
      expect(find.text('行程'), findsOneWidget);
      expect(scope.read(groupsProvider), hasLength(3));
      await tester.tap(find.byTooltip('关闭搜索').last);
      await tester.pumpAndSettle();
      expect(search, findsNothing);
    });
  });

  testWidgets('chat drawer no longer uses a gradient hero header', (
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
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: ChatDrawer(),
          ),
        ),
      ),
    );

    final gradientContainers = find.byWidgetPredicate((widget) {
      if (widget is! Container) {
        return false;
      }
      final decoration = widget.decoration;
      return decoration is BoxDecoration && decoration.gradient != null;
    });

    expect(gradientContainers, findsNothing);
  });

  testWidgets(
      'drawer surfaces active tasks, groups history by date, and scopes overflow actions',
      (tester) async {
    final now = DateTime.now();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final active = ChatGroup(
      id: 1,
      title: 'Running chat',
      lastMessageAt: now.subtract(const Duration(days: 10)),
    );
    final selected = ChatGroup(id: 2, title: 'Today chat', lastMessageAt: now);
    final older = ChatGroup(
      id: 3,
      title: 'Older chat',
      lastMessageAt: now.subtract(const Duration(days: 12)),
    );
    container.read(groupsProvider.notifier).setGroups([selected, active, older]);
    container.read(currentGroupProvider.notifier).state = selected;
    container
        .read(chatSendStateForGroupProvider(1).notifier)
        .setPhase(ChatSendPhase.streamingResponse);
    container.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
      id: 2,
      groupId: 2,
      providerId: 'openai',
      modelId: 'gpt-4.1',
      providerStyle: ChatTurnProviderStyle.openaiResponses,
    );

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: ChatDrawer()),
      ),
    ));
    await tester.pump();

    expect(find.text('GPT'), findsNothing);
    expect(find.text('进行中与待处理 · 1'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('更早'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Running chat')).dy,
        lessThan(tester.getTopLeft(find.text('Today chat')).dy));
    expect(find.byKey(const ValueKey('drawer-actions-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer-actions-3')), findsNothing);
  });

  for (final persistent in [false, true]) {
    testWidgets('drawer inbox opens a saved notice (persistent: $persistent)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(persistent ? 1200 : 320, 780);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final storage = WebChatStorage(preferences);
      final current = ChatGroup(title: '正在阅读');
      current.id = await storage.insertGroup(current);
      final background = ChatGroup(title: '调研资料');
      final backgroundId =
          background.id = await storage.insertGroup(background);
      final turnId = await storage.insertTurn(ChatTurn(
        groupId: backgroundId,
        status: ChatTurnStatus.completed,
        userInput: '核对调研资料目录',
      ));
      final messageId = await storage.insertMessage(
        ChatMessage(
          text: '调研目录已核对',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          payloadJson: {'agentTurnId': turnId, 'isFinalAnswer': true},
        ),
        backgroundId,
      );
      final scope = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(storage),
        sharedPreferencesProvider.overrideWithValue(preferences),
        isBootstrapReadyProvider.overrideWithValue(true),
        artifactLibraryAvailableProvider.overrideWithValue(true),
      ]);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
      });
      scope.read(groupsProvider.notifier).setGroups([current, background]);
      scope.read(currentGroupProvider.notifier).state = current;
      scope.read(inAppTaskNoticesProvider.notifier).record(InAppTaskNotice(
            groupId: backgroundId,
            turnId: turnId,
            messageId: messageId,
            kind: InAppTaskNoticeKind.chatCompleted,
            createdAt: DateTime.now(),
          ));
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: persistent ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(persistent ? 1 : 2),
            ),
            child: child!,
          ),
          home: Scaffold(
            key: scaffold,
            drawer: persistent ? null : const ChatDrawer(),
            body: persistent
                ? const SizedBox(
                    width: 310, child: ChatDrawer(persistent: true))
                : const SizedBox.shrink(),
          ),
        ),
      ));
      if (!persistent) scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();

      final drawer = find.byType(ChatDrawer);
      final inbox = find.byTooltip('未读通知，1 条');
      final library = find.byKey(const ValueKey('drawer-artifact-library'));
      final settings = find.byTooltip(AppChatIcon.settings.label);
      expect(find.text('全部通知'), findsNothing);
      expect(inbox, findsOneWidget);
      expect(find.descendant(of: library, matching: find.text('作品与小应用')),
          findsOneWidget);
      expect(
          tester.getRect(inbox).right, lessThan(tester.getRect(settings).left));
      expect(tester.getRect(library).bottom,
          lessThan(tester.getRect(settings).top));
      expect(tester.takeException(), isNull);
      await tester.tap(inbox);
      await tester.pumpAndSettle();

      final list = find.byKey(const ValueKey('task-notification-list'));
      final notice =
          find.descendant(of: list, matching: find.text(background.title));
      expect(scope.read(inAppTaskNoticesProvider).single.isRead, isFalse);
      await tester.tap(notice);
      await tester.pumpAndSettle();

      expect(scaffold.currentState, isNotNull);
      expect(scaffold.currentState!.isDrawerOpen, isFalse);
      expect(
          find.byKey(const ValueKey('task-notification-list')), findsNothing);
      expect(scope.read(currentGroupProvider)?.id, backgroundId);
      expect(scope.read(visibleMessagesProvider).single.id, messageId);
      expect(scope.read(inAppTaskNoticesProvider), isEmpty);
      if (persistent) {
        expect(
          find.descendant(of: drawer, matching: find.byTooltip(RegExp('^未读通知'))),
          findsNothing,
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'drawer keeps settings at the bottom right (persistent: $persistent)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(persistent ? 1200 : 320, 780);
      addTearDown(tester.view.reset);
      final scope = ProviderContainer();
      addTearDown(scope.dispose);
      final current = ChatGroup(id: 1, title: '正在阅读的对话');
      scope.read(groupsProvider.notifier).setGroups([current]);
      scope.read(currentGroupProvider.notifier).state = current;
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: persistent ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(persistent ? 1 : 2),
              disableAnimations: !persistent,
            ),
            child: child!,
          ),
          home: Scaffold(
            key: scaffold,
            drawer: persistent ? null : const ChatDrawer(),
            body: persistent
                ? const SizedBox(
                    width: 310, child: ChatDrawer(persistent: true))
                : const SizedBox.shrink(),
          ),
        ),
      ));
      if (!persistent) scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();

      final heading = find.text('对话');
      expect(tester.getSemantics(heading),
          containsSemantics(isHeader: true, hasDismissAction: !persistent));
      expect(find.byTooltip('收起侧栏'), findsNothing);
      expect(find.byTooltip('调试中心'), findsNothing);
      expect(find.byKey(const ValueKey('drawer-search-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-drawer-search')), findsNothing);
      expect(find.byTooltip(RegExp('^未读通知')), findsNothing);

      Rect shortcut(AppChatIcon action) {
        final button = find.byTooltip(action.label);
        expect(find.text(action.label), findsNothing);
        expect(tester.getSemantics(button),
            containsSemantics(isButton: true, hasTapAction: true));
        final glyph =
            find.descendant(of: button, matching: find.byIcon(action.icon));
        expect(tester.widget<Icon>(glyph).size, action.size);
        final bounds = tester.getRect(button);
        expect(bounds.shortestSide, greaterThanOrEqualTo(44));
        expect(bounds.width, lessThanOrEqualTo(52));
        return bounds;
      }

      final newChat = shortcut(AppChatIcon.newChat);
      final settings = shortcut(AppChatIcon.settings);
      final drawer = tester.getRect(find.byType(ChatDrawer));
      expect(newChat.center.dx, greaterThan(drawer.center.dx));
      expect(
          newChat.center.dy, closeTo(tester.getRect(heading).center.dy, 2));
      expect(newChat.right, closeTo(settings.right, 1));
      expect(settings.center.dx, greaterThan(drawer.center.dx));
      expect(settings.center.dy, greaterThan(drawer.center.dy));
      expect(drawer.right - settings.right, lessThanOrEqualTo(24));
      expect(find.byTooltip(AppChatIcon.conversationFiles.label), findsNothing);
      expect(tester.takeException(), isNull);

      if (!persistent) {
        tester.semantics.dismiss(find.semantics.byLabel('对话'));
        await tester.pumpAndSettle();
        expect(scaffold.currentState!.isDrawerOpen, isFalse);
      }
    });
  }
}

class _StubSendCoordinator implements ChatSendCoordinator {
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
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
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
  _StubSessionCoordinator({this.onSelect});

  final void Function(ChatGroup)? onSelect;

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
  Future<void> selectGroup(ChatGroup group) async => onSelect?.call(group);

  Future<void> syncDraftGroupProviderStyle() async {}

  @override
  Future<void> updateCurrentGroupWorkspace(String? workspaceId) async {}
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
