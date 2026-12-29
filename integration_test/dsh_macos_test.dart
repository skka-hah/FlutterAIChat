import 'dart:async';

import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/main_labs.dart' as app;
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_card.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const launchUrl = String.fromEnvironment('DSH_E2E_LAUNCH_URL');

  testWidgets('macOS chat through DSH Gateway', (tester) async {
    app.main();
    await _until(
        tester, () => find.byType(ChatPage).evaluate().isNotEmpty, 'chat page');
    final chat = tester.element(find.byType(ChatPage));
    final container = ProviderScope.containerOf(chat, listen: false);
    await _until(
        tester,
        () =>
            container.read(isBootstrapReadyProvider) &&
            !container.read(isInitializingProvider),
        'initialized chat');
    unawaited(Navigator.of(chat).push<void>(
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    ));
    Future<void> tapVisible(Finder target, String stage) async {
      await _until(tester, () => target.evaluate().isNotEmpty, stage);
      await Scrollable.ensureVisible(tester.element(target), alignment: .45);
      await tester.pump();
      await _until(
          tester, () => target.hitTestable().evaluate().isNotEmpty, stage);
      await tester.tap(target);
      await tester.pump();
    }

    final summary = find.byKey(const ValueKey('agent-backend-settings'));
    await tapVisible(summary, 'Labs overview');
    final sheet = find.byKey(const ValueKey('app-bottom-sheet'));
    await tapVisible(find.text('DSH 调试连接'), 'DSH settings');
    final input = find.descendant(of: sheet, matching: find.byType(TextField));
    await _until(tester, () => input.evaluate().isNotEmpty, 'launch URL field');
    expect(sheet, findsOneWidget);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    await tester.enterText(input, launchUrl);
    await tester.pump();
    expect(container.read(dshDebugConnectionProvider), isNull);
    await tapVisible(
        find.widgetWithText(FilledButton, '应用'), 'apply connection');
    await _until(
        tester,
        () =>
            input.evaluate().isEmpty &&
            container.read(dshVerifiedProvider) &&
            find.text('已验证').evaluate().isNotEmpty,
        'verified connection');
    expect(container.read(dshDebugConnectionProvider)?.isEmbedded, isFalse);
    expect(container.read(dshDefaultForNewChatsProvider), isFalse);
    await tapVisible(find.byKey(const ValueKey('dsh-new-chat-switch')),
        'enable new DSH chats');
    expect(container.read(dshDefaultForNewChatsProvider), isTrue);
    await tester.tap(find.byType(AppSheetCloseButton));
    await _until(tester, () => sheet.evaluate().isEmpty, 'close host settings');
    Navigator.of(tester.element(find.byType(SettingsPage))).pop();
    await _until(tester, () => find.byType(SettingsPage).evaluate().isEmpty,
        'chat returned');

    final created = <int>{};
    Future<void> send(String input) async {
      final field = find.byKey(const ValueKey('chat-input-field'));
      await _until(
          tester,
          () =>
              field.hitTestable().evaluate().isNotEmpty &&
              container.read(sendPhaseProvider) == ChatSendPhase.idle &&
              identical(tester.widget<TextField>(field).controller,
                  container.read(textControllerProvider)),
          'idle composer');
      // On macOS the previous send can leave the editor without keyboard focus.
      await tester.tap(field);
      await _until(
          tester,
          () => tester.widget<TextField>(field).focusNode?.hasFocus == true,
          'focused composer');
      await tester.enterText(field, input);
      await tester.pump();
      expect(
          container.read(composerDocumentControllerProvider).exportPlainText(),
          input);
      final button = find.byKey(const ValueKey('chat-input-send-button'));
      await _until(
          tester,
          () =>
              button.hitTestable().evaluate().isNotEmpty &&
              tester.widget<FilledButton>(button).onPressed != null,
          'enabled send');
      await tester.tap(button);
      await _until(tester, () {
        final group = container.read(currentGroupProvider);
        if (group?.backendId != 'dsh' || group?.id == null) return false;
        created.add(group!.id!);
        return container
            .read(messagesForGroupProvider(group.id))
            .any((message) => message.text.contains(input));
      }, 'DSH admitted $input');
    }

    Future<void> message(String marker) => _until(tester, () {
          final id = container.read(currentGroupProvider)?.id;
          return container
              .read(messagesForGroupProvider(id))
              .any((message) => message.text.contains(marker));
        }, marker);

    Future<void> openDecision() async {
      final decision = find.byKey(const ValueKey('pending-decision-button'));
      await _until(tester, () => decision.hitTestable().evaluate().isNotEmpty,
          'pending decision');
      await tester.tap(decision);
      await tester.pump();
    }

    try {
      final newChat = find.byKey(const ValueKey('header-new-chat-button'));
      await _until(tester, () => newChat.hitTestable().evaluate().isNotEmpty,
          'new chat');
      await tester.tap(newChat);
      await _until(tester, () {
        final current = container.read(currentGroupProvider);
        return current?.backendId == dshBackendId &&
            current?.id == null &&
            !container.read(isInitializingProvider);
      }, 'DSH draft');
      await send('DSH fixture text');
      await message('Fixture reply. Complete.');

      await send('DSH fixture stop');
      final stop = find.byKey(const ValueKey('chat-input-stop-icon'));
      await _until(tester, () => stop.evaluate().isNotEmpty, 'stop button');
      final groupId = container.read(currentGroupProvider)!.id;
      await _until(tester, () {
        final preview =
            container.read(runtimeStreamingPreviewForGroupProvider(groupId));
        return preview.messages.any((message) => message.blocks.isNotEmpty);
      }, 'partial streaming reply');
      // The composer rejects immediate second taps on the send/stop control.
      await tester.pump(kDoubleTapTimeout);
      await tester.tap(stop);
      await message('Stop fixture prefix.');
      expect(
        container.read(messagesForGroupProvider(groupId)).any((message) =>
            message.text == 'Stop fixture prefix.' &&
            message.status == MessageStatus.interrupted),
        isTrue,
      );

      await _until(tester, () => stop.evaluate().isEmpty, 'stopped turn');
      await send('DSH fixture question');
      await openDecision();
      final question = find.byType(AskUserQuestionCard);
      await _until(
          tester, () => question.evaluate().isNotEmpty, 'pending question');
      await tapVisible(
          find.descendant(of: question, matching: find.text('Blue')),
          'question choice');
      await tapVisible(find.text('提交并继续'), 'submit answer');
      await _until(tester, () => find.text('提交并继续').evaluate().isEmpty,
          'answered question');
      await message('Result: {"answers":[{"id":"color","selected":["Blue"]}]}');
      await _until(tester, () => stop.evaluate().isEmpty, 'answered turn done');

      await send('DSH fixture approval');
      await openDecision();
      final reject = find.text('拒绝');
      await tapVisible(reject, 'approval card');
      await _until(
          tester, () => reject.evaluate().isEmpty, 'approval decision');
      await message('Result: rejected');
    } finally {
      for (final id in created) {
        await container.read(chatControllerProvider).deleteGroup(id);
      }
    }
  }, skip: launchUrl.isEmpty);
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready,
  String stage,
) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 60));
  }
  expect(ready(), isTrue, reason: stage);
}
