import 'dart:async';

import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/pages/model_management_page.dart';
import 'package:ai_chat/providers/chat_model_selection_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late WebChatStorage storage;
  late SharedPreferences preferences;
  late _LocalSpy local;
  final connected = StateProvider<_Host?>((ref) => null);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    storage = WebChatStorage(preferences);
    local = _LocalSpy();
  });

  ProviderContainer boot({_Host? host, bool configured = true}) {
    final scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      databaseProvider.overrideWithValue(storage),
      appSettingsRepositoryProvider.overrideWithValue(
        AppSettingsRepository(preferences,
            localDefaultsLoader: () async => !configured
                ? null
                : const LlmLocalDefaults(
                    defaultProviderId: 'test',
                    defaultModelId: 'model',
                    providers: [
                      LlmProviderConfig(
                          id: 'test',
                          name: 'Test',
                          apiKey: 'test-key',
                          baseUrl: 'https://example.com/v1',
                          models: [
                            LlmProviderModel(id: 'model', name: 'Model')
                          ]),
                    ],
                  )),
      ),
      chatSendCoordinatorProvider.overrideWithValue(local),
      if (host != null) ...[
        additionalBackendIdsProvider.overrideWithValue({'external'}),
        additionalBackendProvider.overrideWith(
            (ref, id) => id == 'external' ? ref.watch(connected) : null),
        defaultChatBackendIdProvider.overrideWith((ref) =>
            ref.watch(connected) == null ? localAgentBackendId : 'external'),
      ],
    ]);
    addTearDown(scope.dispose);
    if (host != null) scope.read(connected.notifier).state = host;
    return scope;
  }

  Future<ChatGroup> save(ChatGroup group) async =>
      group.copyWith(id: await storage.insertGroup(group));

  test('unknown owners survive a round trip and orphan bindings stay invalid',
      () {
    final scope = boot();
    final registry = scope.read(chatSessionBackendRegistryProvider);
    final metadata = ChatGroup(id: 1, title: 'old').toMap();
    expect(
        ChatGroup.fromMap({...metadata}..remove('backend_id')).isLocal, isTrue);
    for (final id in [null, '', ' ', localAgentBackendId, ' unknown ']) {
      final group = ChatGroup.fromMap({
        ...metadata,
        'backend_id': id,
        'backend_session_id': 'original binding',
      });
      expect(group.isLocal, isFalse);
      expect(group.toMap()['backend_id'], id ?? '');
      expect(group.toMap()['backend_session_id'], 'original binding');
      expect(
          registry.availability(group),
          id == ' unknown '
              ? ChatBackendAvailability.unsupported
              : ChatBackendAvailability.invalid);
    }
  });

  test('an orphan binding cannot enter the local model or send coordinator',
      () async {
    final scope = boot();
    final orphan =
        await save(ChatGroup(title: 'broken', backendSessionId: 'A/1'));
    await scope.read(chatControllerProvider).selectGroup(orphan);
    expect(await scope.read(chatModelSelectionProvider.future), isNull);
    expect(scope.read(chatBackendCapabilitiesProvider).canAttachFiles, isFalse);
    final coordinator = scope.read(Provider<ChatSendCoordinator>((ref) =>
        DefaultChatSendCoordinator(ref,
            onTurnCompleted: (_) => fail('local turn completed'))));
    await expectLater(
        coordinator.sendMessageRequest(
            const SendMessageRequest(text: 'blocked'),
            scheduleAutoSummary: () => fail('local summary'),
            cancelActiveStream: () => fail('local cancellation')),
        throwsStateError);
    expect(await storage.getTurnsByGroup(orphan.id!), isEmpty);
    expect(await storage.getMessagesByGroup(orphan.id!), isEmpty);
    expect(local.calls, 0);
  });

  test(
      'cold startup skips unavailable owners without modifying their checkpoints',
      () async {
    final scope = boot();
    final controller = scope.read(chatControllerProvider);
    final recovery = scope.read(chatRecoveryRepositoryProvider);
    final first = await save(ChatGroup(
        title: 'local',
        lastMessageAt: DateTime.now().subtract(const Duration(minutes: 1))));
    final old = await save(ChatGroup(
        title: 'remote',
        backendId: 'external',
        backendSessionId: 'A/1',
        systemPrompt: 'private'));
    final localTurn = await storage.insertTurn(ChatTurn(
        groupId: first.id!,
        userInput: 'question',
        status: ChatTurnStatus.awaitingUserInteraction));
    const questions = [
      {'id': 'when', 'question': 'When should we meet?'}
    ];
    final localStep = await storage.insertTurnStep(ChatTurnStep(
      turnId: localTurn,
      stepIndex: 0,
      toolName: 'ask_user_question',
      toolArgsJson: const {'questions': questions},
      providerCallId: 'local_question',
      status: ChatTurnStepStatus.planned,
    ));
    await ChatEventRepository(storage).appendAssistantQuestionPrompt(
      turnId: localTurn,
      groupId: first.id!,
      request: AskUserQuestionRequest.fromJson({
        'agentTurnId': localTurn,
        'stepId': localStep,
        'providerCallId': 'local_question',
        'questions': questions,
      }),
      content: 'When should we meet?',
    );
    await storage.insertTurn(ChatTurn(
        groupId: old.id!,
        userInput: 'question',
        status: ChatTurnStatus.awaitingToolConfirmation));
    await storage.insertTurn(ChatTurn(
        groupId: old.id!,
        userInput: 'foreign',
        status: ChatTurnStatus.running));
    recovery.write(old.id!, 'preview', {'text': 'do not touch'});
    recovery.write(old.id!, 'draft', {'text': 'foreign draft'});
    final checkpoints = await ChatTurnRepository(storage)
        .interruptAbandonedTurns(recovery: recovery);
    expect(checkpoints.map((turn) => turn.groupId), [first.id]);
    await controller.loadGroups();
    expect(scope.read(currentGroupProvider)?.id, first.id);
    expect(
        scope.read(groupsProvider).map((group) => group.id), contains(old.id));

    await controller.selectGroup(old);
    expect(
        scope.read(chatBackendSessionErrorProvider(old.id!)), '此版本无法使用该会话的后端');
    expect(scope.read(textControllerProvider).text, isEmpty);
    scope.read(textControllerProvider).text = 'not sent';
    await expectLater(controller.sendMessage('not sent'), throwsStateError);
    await controller.confirmToolInvocation(
        ChatMessage(id: 1, role: MessageRole.assistant, text: 'old approval'));
    controller.cancelStreamSubscription();
    await controller.createLocalGroup();
    expect(scope.read(currentGroupProvider)?.isLocal, isTrue);
    expect(scope.read(currentGroupProvider)?.systemPrompt, isNull);
    expect(scope.read(textControllerProvider).text, isEmpty);
    await controller.selectGroup(old);
    expect(scope.read(textControllerProvider).text, 'not sent');
    expect(recovery.read(old.id!, 'draft')?['text'], 'foreign draft');
    expect(recovery.read(old.id!, 'preview')?['text'], 'do not touch');
    expect((await storage.getGroupById(old.id!))?.backendSessionId, 'A/1');
    expect(
        (await storage.getTurnsByGroup(old.id!)).map((turn) => turn.status),
        unorderedEquals(
            [ChatTurnStatus.awaitingToolConfirmation, ChatTurnStatus.running]));
    expect(await storage.getMessagesByGroup(old.id!), isEmpty);
    expect(local.calls, 0);
  });

  test(
      'the original host owns a pending draft even after switching conversations',
      () async {
    final a = _Host('A');
    final scope = boot(host: a);
    final controller = scope.read(chatControllerProvider);
    await controller.createNewGroup();
    final draft = scope.read(currentGroupProvider)!;
    expect(draft.draftHostIdentity, 'A');
    expect(draft.toMap().values, isNot(contains('A')));
    final editor = scope.read(textControllerProvider);
    final pending = controller.sendMessage('submitted');
    await a.started.future;
    editor.text = 'later input';
    final other = await save(ChatGroup(title: 'other'));
    await controller.selectGroup(other);
    scope.read(textControllerProvider).text = 'other draft';
    a.created.complete('A/1');
    await pending;
    expect(scope.read(currentGroupProvider)?.id, other.id);
    expect(scope.read(textControllerProvider).text, 'other draft');
    final external =
        (await storage.getAllGroups()).singleWhere((group) => !group.isLocal);
    expect(a.sent, [(external.id, 'submitted')]);
    expect(external.backendSessionId, 'A/1');
    expect(await storage.getTurnsByGroup(external.id!), isEmpty);
    await controller.selectGroup(external);
    expect(scope.read(textControllerProvider).text, 'later input');
    expect(local.calls, 0);
  });

  test('replacement host cannot receive a draft or a late first submission',
      () async {
    final a = _Host('A');
    final b = _Host('B');
    final scope = boot(host: a);
    final controller = scope.read(chatControllerProvider);
    await controller.createNewGroup();
    final draft = scope.read(currentGroupProvider)!;
    final pending = controller.sendMessage('before disconnect');
    await a.started.future;
    scope.read(connected.notifier).state = b;
    a.created.complete('A/1');
    await expectLater(pending, throwsStateError);
    expect(scope.read(currentGroupProvider), same(draft));
    await expectLater(
        controller.sendMessage('after disconnect'), throwsStateError);
    expect(b.started.isCompleted, isFalse);
    expect(await storage.getAllGroups(), isEmpty);
    expect(a.sent, isEmpty);
    expect(b.sent, isEmpty);
    final reconnected = _Host('A');
    scope.read(connected.notifier).state = reconnected;
    expect(scope.read(sessionAvailabilityProvider(draft)),
        ChatBackendAvailability.ready);
    expect(reconnected.sent, isEmpty);
    await controller.sendMessage('explicit retry');
    final persisted = (await storage.getAllGroups()).single;
    expect(persisted.backendSessionId, 'A/1');
    expect(persisted.draftHostIdentity, isNull);
    expect(reconnected.started.isCompleted, isFalse);
    expect(reconnected.sent, [(persisted.id, 'explicit retry')]);
    expect(local.calls, 0);
  });

  test(
      'stale history and a matching session number on a different host are ignored',
      () async {
    final a = _Host('A')..history = Completer<ChatBackendHistoryPage>();
    final scope = boot(host: a);
    final controller = scope.read(chatControllerProvider);
    final group = await save(ChatGroup(
        title: 'remote', backendId: 'external', backendSessionId: 'A/1'));
    final pending = controller.selectGroup(group);
    scope.read(connected.notifier).state = null;
    expect(scope.read(sessionAvailabilityProvider(group)),
        ChatBackendAvailability.disconnected);
    scope.read(textControllerProvider).text = 'draft';
    final b = _Host('B');
    scope.read(connected.notifier).state = b;
    a.history!.complete(ChatBackendHistoryPage(messages: [
      ChatMessage(id: 1, role: MessageRole.assistant, text: 'late'),
    ]));
    await pending;
    expect(scope.read(messagesProvider), isEmpty);
    await expectLater(controller.sendMessage('draft'), throwsStateError);
    await controller.loadMessages();
    expect(scope.read(chatBackendSessionErrorProvider(group.id!)),
        '请在设置中重新连接此会话的原宿主');
    expect(scope.read(textControllerProvider).text, 'draft');
    expect(b.sent, isEmpty);
    final reconnected = _Host('A');
    scope.read(connected.notifier).state = reconnected;
    await controller.loadMessages();
    expect(scope.read(chatBackendSessionErrorProvider(group.id!)), isNull);
    expect(scope.read(textControllerProvider).text, 'draft');
    expect(reconnected.sent, isEmpty);
    expect(local.calls, 0);
  });

  test('an obsolete approval cannot consume a matching request after reconnect',
      () async {
    final host = _Host('A');
    final scope = boot(host: host);
    final controller = scope.read(chatControllerProvider);
    final group = await save(ChatGroup(
        title: 'remote', backendId: 'external', backendSessionId: 'A/1'));
    await controller.selectGroup(group);
    ChatBackendPendingInteraction approval() => ChatBackendPendingInteraction(
          reference: ChatBackendInteractionReference(
            backendId: group.backendId,
            appSessionId: group.id,
            executionId: '1',
            interactionId: '1',
            kind: 'tool_confirmation',
          ),
          title: 'Confirm',
          prompt: 'Continue?',
          actions: const ['allow'],
        );
    final stale = approval();
    final pending = scope.read(
        chatBackendPendingInteractionsForSessionProvider(group.id!).notifier);
    pending.state = [stale];
    scope.read(connected.notifier).state = null;
    await controller.resolveBackendPendingInteraction(stale, action: 'allow');
    expect(host.resolved, isEmpty);
    final next = _Host('A');
    scope.read(connected.notifier).state = next;
    final current = approval();
    pending.state = [current];
    await controller.resolveBackendPendingInteraction(stale, action: 'allow');
    expect(next.resolved, isEmpty);
    await controller.resolveBackendPendingInteraction(current, action: 'allow');
    await controller.resolveBackendPendingInteraction(current, action: 'allow');
    expect(next.resolved, [current.reference]);
    expect(local.calls, 0);
  });

  test('deleting an inaccessible conversation cannot contact the new host',
      () async {
    final b = _Host('B');
    final scope = boot(host: b);
    final controller = scope.read(chatControllerProvider);
    final localGroup = await save(ChatGroup(title: 'local'));
    final group = await save(ChatGroup(
        title: 'remote', backendId: 'external', backendSessionId: 'A/1'));
    await controller.loadGroups();
    await controller.selectGroup(group);
    final late = scope.read(
        chatBackendPresentationSinkProvider(chatBackendSessionFor(group)));
    await controller.deleteGroup(group.id!);
    late.addMessage(ChatMessage(role: MessageRole.assistant, text: 'late'));
    expect(await storage.getGroupById(group.id!), isNull);
    expect(scope.read(currentGroupProvider)?.id, localGroup.id);
    expect(scope.read(messagesForGroupProvider(group.id!)), isEmpty);
    expect(b.sent, isEmpty);
    expect(local.calls, 0);
  });

  test('an unconfigured draft opens without granting a local execution runtime',
      () async {
    final scope = boot(configured: false);
    final service = scope.read(sessionRuntimeConfigServiceProvider);
    expect(await service.createDraftRuntimeIfConfigured(), isNull);
    await expectLater(service.createDraftRuntime(), throwsStateError);
    await scope.read(appSettingsRepositoryProvider).saveProvider(
          const LlmProviderConfig(
              id: 'empty',
              name: 'Empty',
              apiKey: 'test-key',
              baseUrl: 'https://example.com/v1',
              models: []),
        );
    expect(await service.createDraftRuntimeIfConfigured(), isNull);
    expect(await storage.getAllGroups(), isEmpty);
  });

  testWidgets(
      'first launch without models opens settings and can switch a focused draft to a host',
      (tester) async {
    final host = _Host('A');
    final scope = boot(host: host, configured: false);
    scope.read(connected.notifier).state = null;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
          theme: AppTheme.light(), home: const ChatPage(title: 'chat')),
    ));
    await tester.pumpAndSettle();
    expect(scope.read(currentGroupProvider)?.isLocal, isTrue);
    expect(scope.read(isInitializingProvider), isFalse);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);
    expect(find.text('未配置模型'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-top-model-chip')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelManagementPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(ModelManagementPage))).pop();
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('chat-input-field')), 'local');
    await tester.pump();
    scope.read(connected.notifier).state = host;
    await tester.tap(find.byKey(const ValueKey('header-new-chat-button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(scope.read(currentGroupProvider)?.draftHostIdentity, 'A');
    expect(scope.read(textControllerProvider).text, isEmpty);
    expect(host.started.isCompleted, isFalse);
    final editor = scope.read(textControllerProvider);
    final input = find.byKey(const ValueKey('chat-input-field'));
    host.created.complete('A/1');
    for (final text in ['first submission', 'second submission']) {
      await tester.enterText(input, text);
      await tester.pumpAndSettle();
      expect(scope.read(textControllerProvider), same(editor));
      expect(scope.read(composerDocumentControllerProvider).exportPlainText(),
          text);
      await tester.tap(find.byKey(const ValueKey('chat-input-send-button')));
      await tester.pumpAndSettle();
      expect(scope.read(textControllerProvider).text, isEmpty);
    }
    final id = scope.read(currentGroupProvider)!.id;
    expect(host.sent, [(id, 'first submission'), (id, 'second submission')]);
    expect(local.calls, 0);
  });

  testWidgets(
      'deletion keeps the focused editor alive until TextField switches',
      (tester) async {
    final group = await save(ChatGroup(title: 'old'));
    final scope = boot();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
          theme: AppTheme.light(), home: const ChatPage(title: 'chat')),
    ));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('chat-input-field'));
    await tester.enterText(input, 'old');
    await tester.pumpAndSettle();
    final old = scope.read(activeComposerDraftProvider);
    final pending = old.beginSubmission();
    final focus = scope.read(focusNodeProvider);
    focus.unfocus();
    await tester.pumpAndSettle();
    await scope.read(chatControllerProvider).deleteGroup(group.id!);
    await tester.idle();
    expect(pending.isLatest, isFalse);
    expect(tester.widget<TextField>(input).controller, same(old.text));
    // A desktop focus callback updates the outgoing selection after the
    // provider has switched but before Flutter has rebuilt the text field.
    focus.requestFocus();
    await tester.idle();
    old.text.selection = const TextSelection.collapsed(offset: 1);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller, isNot(same(old.text)));
    expect(scope.read(textControllerProvider).text, isEmpty);
    expect(() => old.text.addListener(() {}), throwsFlutterError);
    expect(() => old.document.addListener(() {}), throwsFlutterError);
  });

  for (final theme in AppThemeSpec.builtInThemes()) {
    testWidgets('unavailable history keeps the original editor (${theme.id})',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final old = await save(ChatGroup(
          title: 'old', backendId: 'retired', backendSessionId: 'A/1'));
      final scope = boot();
      final controller = scope.read(chatControllerProvider);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
            theme: AppTheme.fromSpec(theme),
            builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      disableAnimations: true,
                      textScaler: const TextScaler.linear(2)),
                  child: child!,
                ),
            home: const ChatPage(title: 'chat')),
      ));
      await tester.pumpAndSettle();
      expect(scope.read(currentGroupProvider)?.isLocal, isTrue);
      await controller.selectGroup(old);
      await tester.pumpAndSettle();
      expect(find.text('此版本无法使用该会话的后端'), findsOneWidget);
      final input = find.byKey(const ValueKey('chat-input-field'));
      await tester.enterText(input, 'keep me');
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<FilledButton>(
                  find.byKey(const ValueKey('chat-input-send-button')))
              .onPressed,
          isNull);
      tester.widget<TextField>(input).onSubmitted!('keep me');
      await tester.pump();
      expect(scope.read(textControllerProvider).text, 'keep me');
      final exit = find.widgetWithText(TextButton, '新建本地对话');
      expect(tester.getSize(exit).height, greaterThanOrEqualTo(44));
      await tester.tap(exit);
      await tester.pumpAndSettle();
      expect(scope.read(currentGroupProvider)?.isLocal, isTrue);
      expect(scope.read(textControllerProvider).text, isEmpty);
      await controller.selectGroup(old);
      await tester.pumpAndSettle();
      expect(scope.read(textControllerProvider).text, 'keep me');
      expect(local.calls, 0);
    });
  }
}

class _LocalSpy extends Fake implements ChatSendCoordinator {
  int calls = 0;

  @override
  Future<void> sendMessageRequest(
    SendMessageRequest request, {
    required VoidCallback scheduleAutoSummary,
    required VoidCallback cancelActiveStream,
  }) async {
    calls++;
  }

  @override
  Future<void> confirmToolInvocation(ChatMessage message,
      {bool trustTool = false}) async {
    calls++;
  }
}

class _Host extends Fake
    implements
        ChatSessionBackend,
        HostedChatBackend,
        ChatBackendSessionCreator {
  _Host(this.hostIdentity);

  @override
  final String hostIdentity;
  @override
  String get backendId => 'external';
  final started = Completer<void>();
  final created = Completer<String>();
  final sent = <(int, String)>[];
  final resolved = <ChatBackendInteractionReference>[];
  Completer<ChatBackendHistoryPage>? history;

  @override
  Future<void> resolveInteraction(
    ChatBackendSession session,
    ChatBackendInteractionReference interaction, {
    required String action,
    Map<String, Object?> payload = const {},
    required ChatBackendPresentationSink presentation,
  }) async {
    resolved.add(interaction);
    presentation.setPendingInteractions(const []);
  }

  @override
  ChatBackendCapabilities capabilitiesFor(ChatBackendSession session) =>
      const ChatBackendCapabilities();

  @override
  ChatBackendAvailability checkBinding(String binding) =>
      binding == '$hostIdentity/1'
          ? ChatBackendAvailability.ready
          : ChatBackendAvailability.disconnected;

  @override
  Future<String> createSession() {
    started.complete();
    return created.future;
  }

  @override
  Future<ChatBackendHistoryPage> loadHistory(ChatBackendSession session,
          {String? cursor, required int limit}) async =>
      history?.future ??
      Future.value(const ChatBackendHistoryPage(messages: []));

  @override
  Future<void> sendMessage(ChatBackendSession session,
      SendMessageRequest request, ChatBackendPresentationSink presentation,
      {required void Function() onTurnCompleted}) async {
    sent.add((session.appSessionId, request.text));
  }
}
