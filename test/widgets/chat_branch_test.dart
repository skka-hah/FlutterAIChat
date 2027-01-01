import 'dart:async';

import 'package:ai_chat/controllers/chat_branch_controller.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_input.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_branch_sheet.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _History extends WebChatStorage {
  _History(super.preferences);

  Completer<void>? waitForRead;
  bool failRead = false;
  int reads = 0;

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async {
    reads++;
    await waitForRead?.future;
    if (failRead) throw StateError('read failed');
    return super.getEventsByTurn(turnId);
  }
}

class _DelayedSettings extends SessionRuntimeConfigService {
  _DelayedSettings()
      : super(settingsRepository: null, runtimeConfigRepository: null);
  Completer<SessionRuntimeConfig?>? gate;
  @override
  Future<SessionRuntimeConfig?> createDraftRuntimeIfConfigured(
          {SessionRuntimeConfig? currentRuntime}) =>
      gate?.future ?? Future.value(null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ask = '杭州两日游怎么安排？';
  const reply = '周六去西湖。\n周日去西溪湿地。';
  const quote = '> 提问\n> $ask\n\n> 回答\n> 周六去西湖。\n> 周日去西溪湿地。';
  late ProviderContainer scope;
  late _History store;
  late ChatGroup original;
  late int turn;
  late ChatMessage question;
  late ChatMessage answer;
  late ChatBranchController branch;
  late _DelayedSettings settings;

  Future<void> saveExchange(String response) async {
    final id = original.id!;
    turn = await store.insertTurn(ChatTurn(
      groupId: id,
      status: ChatTurnStatus.completed,
      userInput: ask,
      finalResponseText: response,
      providerStateJson: const {'state': 'private'},
    ));
    final first = await store.insertMessage(
        ChatMessage(
          role: MessageRole.user,
          text: ask,
          status: MessageStatus.completed,
        ),
        id);
    final last = await store.insertMessage(
        ChatMessage(
          role: MessageRole.assistant,
          text: response,
          status: MessageStatus.completed,
          reasoningContent: '不展示的推理',
          payloadJson: {'agentTurnId': turn, 'isFinalAnswer': true},
        ),
        id);
    final events = ChatEventRepository(store);
    await events.appendUserMessage(
        turnId: turn,
        groupId: id,
        content: ask,
        extraPayloadJson: {'messageId': first});
    await events.appendFinalAnswer(
        turnId: turn, groupId: id, content: response);
    final messages = await store.getMessagesByGroup(id);
    question = messages.firstWhere((message) => message.id == first);
    answer = messages.firstWhere((message) => message.id == last);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = _History(prefs);
    final id = await store.insertGroup(ChatGroup(
        title: '周末出游', workspaceId: 'private', systemPrompt: '仅限原会话'));
    original = (await store.getGroupById(id))!;
    await saveExchange(reply);
    settings = _DelayedSettings();
    scope = ProviderContainer(overrides: [
      sessionRuntimeConfigServiceProvider.overrideWithValue(settings),
      databaseProvider.overrideWithValue(store),
      sharedPreferencesProvider.overrideWithValue(prefs),
      appSettingsRepositoryProvider.overrideWithValue(
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null),
      ),
      defaultChatBackendIdProvider.overrideWithValue('external'),
      hasMoreMessagesProvider.overrideWith((ref) => false),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state = original;
    scope.read(groupsProvider.notifier).setGroups([original]);
    scope
        .read(selectedMessagesNotifierProvider)
        .setMessages([question, answer]);
    branch = scope.read(chatBranchControllerProvider);
  });

  Future<void> menu(WidgetTester tester, {bool composer = false}) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: composer
                  ? const Column(children: [
                      Expanded(child: ChatMessageList()),
                      ChatInput()
                    ])
                  : const ChatMessageList())),
    ));
    await tester.pumpAndSettle();
    await tester.longPress(find.text(ask).first);
    await tester.pumpAndSettle();
  }

  Future<void> preview(WidgetTester tester,
      {bool composer = false, String expectedAnswer = reply}) async {
    await menu(tester, composer: composer);
    await tester.tap(find.text('从这里新建分支'));
    await tester.pumpAndSettle();
    expect(find.text('来自「周末出游」'), findsOneWidget);
    expect(find.textContaining('可编辑后发送'), findsOneWidget);
    expect(find.text('引用的提问'), findsOneWidget);
    expect(find.text('引用的回答'), findsOneWidget);
    final markdown = tester.widget<MarkdownBody>(find.descendant(
        of: find.byKey(const ValueKey('branch-preview')),
        matching: find.byType(MarkdownBody)));
    expect(markdown.data, expectedAnswer);
    expect(markdown.onTapLink, isNull);
    expect(markdown.imageBuilder, isNotNull);
    expect(find.text(quote), findsNothing);
  }

  testWidgets('local branch previews keep media captions without opening media',
      (tester) async {
    await tester.runAsync(() => saveExchange('先过桥。\n\n```answer-media\n'
        '{"type":"photo","id":"abc123def456","caption":"入口在对岸"}\n```'));
    scope.read(selectedMessagesNotifierProvider).setMessages([question, answer]);
    await preview(tester, expectedAnswer: '先过桥。\n\n入口在对岸');
  });

  testWidgets(
      'only selected text enters a fresh local draft, never the original history',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final saved = scope.read(activeComposerDraftProvider);
    saved.text.text = '原问题草稿';
    saved.document.insertCommand('/verify');
    await preview(tester, composer: true);
    await tester.tap(find.text('提问'));
    await tester.pumpAndSettle();
    const answerOnly = '> 回答\n> 周六去西湖。\n> 周日去西溪湿地。';
    expect(find.text('引用的提问'), findsNothing);
    expect(find.text('引用的回答'), findsOneWidget);
    await tester.tap(find.text('回答'));
    await tester.pumpAndSettle();
    expect(find.text('请至少选择一项'), findsOneWidget);
    final create = find.widgetWithText(FilledButton, '新建分支草稿');
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.tap(find.text('回答'));
    await tester.pumpAndSettle();
    await tester.tap(create);
    await tester.pumpAndSettle();

    final target = scope.read(currentGroupProvider)!;
    expect(target.id, isNull);
    expect(target.isLocal, isTrue);
    expect(target.systemPrompt, isNull);
    expect(target.workspaceId, isNull);
    final draft = scope.read(activeComposerDraftProvider);
    expect(draft, isNot(same(saved)));
    expect(draft.text.text, '$answerOnly\n\n');
    expect(draft.text.selection.extentOffset, draft.text.text.length);
    expect(draft.document.exportPlainText(), answerOnly);
    final field = find.descendant(
        of: find.byType(ChatInput), matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(field).controller, same(draft.text));
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await tester.enterText(field, '${draft.text.text}如果下雨呢？');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(draft.document.exportPlainText(), '$answerOnly\n\n如果下雨呢？');
    expect(draft.document.nodes, isEmpty);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    expect(scope.read(messagesProvider), isEmpty);
    expect(scope.read(chatSendStateProvider).phase, ChatSendPhase.idle);
    expect(await store.getAllGroups(), hasLength(1));
    expect(await store.getMessagesByGroup(original.id!), hasLength(2));
    expect(await store.getTurnsByGroup(original.id!), hasLength(1));
    expect(await store.getEventsByTurn(turn), hasLength(2));
    expect(
        scope
            .read(chatRecoveryRepositoryProvider)
            .read(SessionRuntimeConfigService.draftGroupId, 'draft')?['text'],
        draft.text.text);
    scope.read(currentGroupProvider.notifier).state = original;
    expect(scope.read(activeComposerDraftProvider), same(saved));
    expect(saved.document.nodes, hasLength(1));
    expect(saved.text.text, '原问题草稿');
  });

  testWidgets(
      'a failure stays on the original; closing during retry cancels creation',
      (tester) async {
    await preview(tester);
    store.failRead = true;
    await tester.tap(find.text('新建分支草稿'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法核实'), findsOneWidget);
    store.failRead = false;
    final gate = store.waitForRead = Completer<void>();
    await tester.tap(find.text('新建分支草稿'));
    await tester.pump();
    expect(find.text('正在核对问答'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider), same(original));
    expect(scope.read(activeComposerDraftProvider).hasContent, isFalse);
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
  });

  testWidgets(
      'large text retains a reachable draft action and excludes attachments',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 620);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await preview(tester);
    question.attachments = [
      ChatAttachment.image(
          localId: 'local',
          fileName: 'private.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready,
          localPath: '/workspaces/private/private.png'),
    ];
    final button = find.text('新建分支草稿').hitTestable();
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(scope.read(textControllerProvider).text, '$quote\n\n');
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    expect(question.attachments, hasLength(1));
  });

  testWidgets('long formatted previews scroll below the persistent selectors',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final content =
        List.generate(45, (index) => '第 ${index + 1} 段详细行程。').join('\n\n');
    await tester.runAsync(() => saveExchange(content));
    scope
        .read(selectedMessagesNotifierProvider)
        .setMessages([question, answer]);
    final source = branch.capture(question)!;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showChatBranchSheet(context, branch, source),
            child: const Text('打开分支预览'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开分支预览'));
    await tester.pumpAndSettle();
    final select = find.text('提问');
    final create = find.widgetWithText(FilledButton, '新建分支草稿');
    final position = tester.getTopLeft(select);
    final footer = tester.getTopLeft(create);
    final preview = find.byKey(const ValueKey('branch-preview-scroll'));
    await tester.drag(preview, const Offset(0, -330));
    await tester.pumpAndSettle();
    final scrollable =
        find.descendant(of: preview, matching: find.byType(Scrollable));
    expect(tester.state<ScrollableState>(scrollable).position.pixels,
        greaterThan(0));
    expect(tester.getTopLeft(select), position);
    expect(tester.getTopLeft(create), footer);
    expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
  });

  testWidgets('a tool turn explains branch unavailability on opening the sheet',
      (tester) async {
    await tester.runAsync(() => store.insertTurnStep(ChatTurnStep(
          turnId: turn,
          stepIndex: 1,
          toolName: 'Read',
          toolArgsJson: const {},
          status: ChatTurnStepStatus.completed,
        )));
    await preview(tester);
    expect(find.textContaining('包含工具步骤'), findsOneWidget);
    final create = find.widgetWithText(FilledButton, '新建分支草稿');
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(scope.read(currentGroupProvider), same(original));
  });

  test('external, interrupted, stale, unowned or busy rows are ineligible', () {
    final selected = scope.read(currentGroupProvider.notifier);
    for (final foreign in [
      original.copyWith(backendId: 'external', backendSessionId: 'remote'),
      original.copyWith(backendSessionId: 'invalid'),
    ]) {
      selected.state = foreign;
      expect(branch.capture(question), isNull);
    }
    selected.state = original;
    answer.status = MessageStatus.interrupted;
    expect(branch.capture(question), isNull);
    answer.status = MessageStatus.completed;
    question.status = MessageStatus.failed;
    expect(branch.capture(question), isNull);
    question.status = MessageStatus.completed;
    expect(branch.capture(question.copyWith()), isNull);
    final marker = answer.payloadJson;
    answer.payloadJson = null;
    expect(branch.capture(question), isNull);
    answer.payloadJson = marker;
    scope
        .read(selectedChatSendNotifierProvider)
        .setPhase(ChatSendPhase.awaitingConfirmation);
    expect(branch.capture(question), isNull);
    expect(store.reads, 0);
  });

  testWidgets('unavailable branch stays visible and explains its requirement',
      (tester) async {
    answer.payloadJson = null;
    await menu(tester);
    expect(find.text('从这里新建分支'), findsOneWidget);
    expect(find.text('需要一组可核实的已完成问答'), findsOneWidget);
    await tester.tap(find.text('从这里新建分支'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBottomSheetScaffold), findsNothing);
    expect(scope.read(currentGroupProvider), same(original));
  });

  test('a persisted tool step or an incomplete turn cannot be carried over',
      () async {
    final source = branch.capture(question)!;
    final saved = (await store.getTurn(turn))!;
    await store.updateTurn(
        saved.copyWith(status: ChatTurnStatus.awaitingUserInteraction));
    expect((await branch.prepare(source, quote)).draft, isNull);
    await store.updateTurn(saved);
    await store.insertTurnStep(ChatTurnStep(
        turnId: turn,
        stepIndex: 1,
        toolName: 'Read',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.completed));
    final unsupported = await branch.prepare(source, quote);
    expect(unsupported.draft, isNull);
    expect(unsupported.issue, ChatBranchIssue.unsupported);
    expect(scope.read(currentGroupProvider), same(original));
  });

  test('row edits and leaving then returning invalidate an open preview',
      () async {
    final source = branch.capture(question)!;
    final checked = (await branch.prepare(source, quote)).draft!;
    answer.text = '答案已变化';
    expect(await checked.open(), isNotNull);
    answer.text = reply;
    final gate = store.waitForRead = Completer<void>();
    final pending = branch.prepare(source, quote);
    await Future<void>.delayed(Duration.zero);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 99, title: '其他会话');
    scope.read(currentGroupProvider.notifier).state = original;
    gate.complete();
    expect((await pending).draft, isNull);
    expect(scope.read(currentGroupProvider), same(original));
  });

  for (final switched in [false, true]) {
    test('new input wins while the target initializes (switch $switched)',
        () async {
      final checked =
          (await branch.prepare(branch.capture(question)!, quote)).draft!;
      final gate = settings.gate = Completer<SessionRuntimeConfig?>();
      final opening = checked.open();
      await Future<void>.delayed(Duration.zero);
      final target = scope.read(currentGroupProvider)!;
      expect(target.id, isNull);
      if (switched) {
        scope.read(currentGroupProvider.notifier).state =
            ChatGroup(title: '另一份新草稿');
      }
      final editor = scope.read(activeComposerDraftProvider)
        ..text.text = '刚写下的内容';
      gate.complete(null);
      expect(await opening, isNotNull);
      expect(editor.text.text, '刚写下的内容');
      expect(editor.document.plainText, isEmpty);
    });
  }

  test('both unassigned editor input and a recovered checkpoint are preserved',
      () async {
    final unsaved = ChatGroup(title: '未发送', backendId: 'external');
    scope.read(currentGroupProvider.notifier).state = unsaved;
    final other = scope.read(activeComposerDraftProvider);
    other.document.insertCommand('/test');
    scope.read(currentGroupProvider.notifier).state = original;
    final checked =
        (await branch.prepare(branch.capture(question)!, quote)).draft!;
    expect(await checked.open(), contains('保留原稿'));
    expect(scope.read(currentGroupProvider), same(original));
    expect(other.document.nodes, hasLength(1));
    other.document.removeCommand('/test');
    final recovery = scope.read(chatRecoveryRepositoryProvider);
    recovery.write(
        SessionRuntimeConfigService.draftGroupId, 'draft', {'text': '旧草稿'});
    expect(await checked.open(), contains('保留原稿'));
    expect(
        recovery.read(
            SessionRuntimeConfigService.draftGroupId, 'draft')?['text'],
        '旧草稿');
    expect(scope.read(currentGroupProvider), same(original));
  });

  test('an interrupted first send keeps its own recovery destination',
      () async {
    final recovery = scope.read(chatRecoveryRepositoryProvider);
    final opening = DateTime.now();
    recovery.draftFollowUps(opening).recover(
        null, const SendMessageRequest(text: '待找回的首发'),
        isPrimary: true);
    final checked =
        (await branch.prepare(branch.capture(question)!, quote)).draft!;
    expect(await checked.open(), contains('保留原稿'));
    expect(recovery.latestOpeningDraft, opening);
    expect(scope.read(currentGroupProvider), same(original));
  });
}
