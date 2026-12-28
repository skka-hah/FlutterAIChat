import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/dsh/dsh_settings_controller.dart';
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
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android embedded DSH through settings and chat', (tester) async {
    var stage = 'credentials';
    final support = await getApplicationSupportDirectory();
    final credential = File('${support.path}/dsh-ui-test-key');
    final report = File('${support.path}/dsh-ui-test-result');
    final savedGroups = File('${support.path}/dsh-ui-test-groups');
    final resume = File('${support.path}/dsh-ui-test-resume');
    Future<void> Function()? restoreKey;
    try {
      final restoring = await resume.exists();
      if (restoring) await resume.delete();
      final key = restoring ? null : (await credential.readAsString()).trim();
      if (key != null) {
        await credential.delete();
        expect(key.isNotEmpty, isTrue, reason: 'Missing embedded host key');
      }
      app.main();
      stage = 'open settings';
      await waitFor(tester, () => find.byType(ChatPage).evaluate().isNotEmpty);
      final chat = tester.element(find.byType(ChatPage));
      final container = ProviderScope.containerOf(chat, listen: false);
      await waitFor(
          tester,
          () =>
              container.read(isBootstrapReadyProvider) &&
              !container.read(isInitializingProvider));
      unawaited(Navigator.of(chat).push<void>(
        MaterialPageRoute(builder: (_) => const SettingsPage()),
      ));
      Future<void> tapVisible(Finder target) async {
        await waitFor(tester, () => target.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(tester.element(target), alignment: .45);
        await tester.pump();
        await waitFor(tester, () => target.hitTestable().evaluate().isNotEmpty);
        await tester.tap(target);
        await tester.pump();
      }

      final summary = find.byKey(const ValueKey('agent-backend-settings'));
      await tapVisible(summary);
      final sheet = find.byKey(const ValueKey('app-bottom-sheet'));
      final embedded = find.byKey(const ValueKey('dsh-embedded-start'));
      await waitFor(tester, () => embedded.evaluate().isNotEmpty);
      expect(sheet, findsOneWidget);
      expect(container.read(dshDebugConnectionProvider), isNull);
      expect(container.read(dshDefaultForNewChatsProvider), isFalse);
      // The recovery run only reads existing sessions. It must not submit a
      // blank editor or change an existing installation's saved credential.
      if (key != null) {
        stage = 'configure embedded test credential';
        final repository = container.read(dshSettingsRepositoryProvider);
        final original = await repository.getDshApiKey();
        restoreKey = () => repository.setDshApiKey(original);
        await tapVisible(find.text('DeepSeek API Key'));
        final input =
            find.descendant(of: sheet, matching: find.byType(TextField));
        await waitFor(tester, () => input.evaluate().isNotEmpty);
        expect(tester.widget<TextField>(input).obscureText, isTrue);
        await tester.enterText(input, key);
        await tester.pump();
        await tapVisible(find.widgetWithText(FilledButton, '保存'));
        await waitFor(
            tester,
            () =>
                input.evaluate().isEmpty &&
                container.read(dshApiKeyProvider).valueOrNull == key &&
                embedded.evaluate().isNotEmpty &&
                tester.widget<TextButton>(embedded).onPressed != null);
      }

      stage = 'start and authenticate embedded host';
      await tapVisible(embedded);
      // The first launch unpacks tens of thousands of files on the device.
      // Only that step gets a longer deadline. Surface real host errors early.
      await waitFor(tester, () {
        if (container.read(dshSettingsControllerProvider) ==
            DshSettingsAction.startFailed) {
          fail('Embedded host startup failed');
        }
        if (container.read(dshDebugConnectionProvider) != null &&
            container.read(dshConnectionVerificationProvider).hasError) {
          fail('Gateway verification failed');
        }
        return container.read(dshVerifiedProvider) &&
            find.text('已验证').evaluate().isNotEmpty;
      },
          timeout: restoring
              ? const Duration(seconds: 55)
              : const Duration(minutes: 6));
      expect(container.read(dshDebugConnectionProvider)?.isEmbedded, isTrue);
      expect(container.read(dshDebugConnectionProvider)?.usedFallback, isFalse,
          reason: 'The current bundle must pass verification');
      expect(container.read(dshDefaultForNewChatsProvider), isFalse);
      if (restoreKey != null) {
        await restoreKey();
        restoreKey = null;
        container.invalidate(dshApiKeyProvider);
      }

      Future<void> closeSettings() async {
        await tester.tap(find.byType(AppSheetCloseButton));
        await waitFor(tester, () => sheet.evaluate().isEmpty);
        Navigator.of(tester.element(find.byType(SettingsPage))).pop();
        await waitFor(
            tester, () => find.byType(SettingsPage).evaluate().isEmpty);
      }

      if (restoring) {
        stage = 'restore both persisted conversations after force-stop';
        final ids =
            (jsonDecode(await savedGroups.readAsString()) as List).cast<int>();
        expect(ids.toSet(), hasLength(2));
        await closeSettings();
        await waitFor(
          tester,
          () => ids.every((id) =>
              container.read(groupsProvider).any((group) => group.id == id)),
        );
        for (final (index, id) in ids.indexed) {
          final group = container.read(groupsProvider).singleWhere(
                (group) => group.id == id,
              );
          await container.read(chatControllerProvider).selectGroup(group);
          final marker =
              index == 0 ? 'ANDROID_UI_LIVE_42' : 'ANDROID_PARALLEL_OK';
          await waitFor(
            tester,
            () => container.read(messagesForGroupProvider(id)).any(
                  (message) =>
                      message.isAssistant && message.text.contains(marker),
                ),
          );
        }
        await savedGroups.delete();
        await report.writeAsString(
            'PASS restored both conversations after App force-stop');
        return;
      }
      final toggle = find.byKey(const ValueKey('dsh-new-chat-switch'));
      await tapVisible(toggle);
      expect(container.read(dshDefaultForNewChatsProvider), isTrue);
      await closeSettings();
      Future<void> newConversation() async {
        final newChat = find.byKey(const ValueKey('header-new-chat-button'));
        await waitFor(
            tester, () => newChat.hitTestable().evaluate().isNotEmpty);
        await tester.tap(newChat);
        await waitFor(tester, () {
          final current = container.read(currentGroupProvider);
          return current?.backendId == dshBackendId &&
              current?.id == null &&
              !container.read(isInitializingProvider);
        });
      }

      await newConversation();

      Future<void> send(String prompt) async {
        final field = find.byKey(const ValueKey('chat-input-field'));
        await waitFor(
            tester,
            () =>
                field.hitTestable().evaluate().isNotEmpty &&
                container.read(sendPhaseProvider) == ChatSendPhase.idle);
        await tester.tap(field);
        await tester.pump();
        await tester.enterText(field, prompt);
        await tester.pump();
        expect(
          container.read(composerDocumentControllerProvider).exportPlainText(),
          prompt,
        );
        final sendButton = find.byKey(const ValueKey('chat-input-send-button'));
        await waitFor(
            tester,
            () =>
                sendButton.hitTestable().evaluate().isNotEmpty &&
                tester.widget<FilledButton>(sendButton).onPressed != null);
        await tester.tap(sendButton);
      }

      bool hasReply(String marker) {
        final group = container.read(currentGroupProvider);
        return group?.backendId == dshBackendId &&
            group?.id != null &&
            container.read(messagesForGroupProvider(group!.id)).any(
                  (message) =>
                      message.isAssistant && message.text.contains(marker),
                );
      }

      stage = 'live text reply';
      await send('Reply exactly ANDROID_UI_LIVE_42. Do not call tools.');
      await waitFor(
          tester,
          () =>
              hasReply('ANDROID_UI_LIVE_42') &&
              container.read(sendPhaseProvider) == ChatSendPhase.idle);
      stage = 'live question';
      await send(
          'Call ask_user_question now. Ask which color I prefer, with choices Blue and Red. After I answer, repeat the chosen color.');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 500));
      final decision = find.byKey(const ValueKey('pending-decision-button'));
      await waitFor(tester, () => decision.hitTestable().evaluate().isNotEmpty);
      await tester.tap(decision);
      final card = find.byType(AskUserQuestionCard);
      await waitFor(tester, () => card.evaluate().isNotEmpty);
      final blue = find.descendant(of: card, matching: find.text('Blue'));
      await waitFor(tester, () => blue.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(tester.element(blue.first),
          alignment: 0.2);
      await tester.pump(const Duration(milliseconds: 500));
      stage = 'select live answer';
      await tester.tap(blue.hitTestable().first);
      await tester.pump(const Duration(milliseconds: 500));
      final submit = find.text('提交并继续');
      await Scrollable.ensureVisible(tester.element(submit), alignment: 0.35);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(submit.hitTestable());
      stage = 'submit live answer';
      await waitFor(
          tester,
          () =>
              submit.evaluate().isEmpty &&
              container.read(sendPhaseProvider) == ChatSendPhase.idle &&
              hasReply('Blue'));
      stage = 'stop only the selected live session';
      final firstGroup = container.read(currentGroupProvider)!;
      await send(
          'Write a numbered list of 300 ordinary household objects. Write every item, with one short description apiece.');
      await waitFor(
        tester,
        () => container
            .read(runtimeStreamingPreviewForGroupProvider(firstGroup.id))
            .messages
            .any((message) => message.blocks.isNotEmpty),
      );
      await newConversation();
      await send('Reply exactly ANDROID_PARALLEL_OK. Do not call tools.');
      await waitFor(tester, () {
        final group = container.read(currentGroupProvider);
        return group?.id != null &&
            group?.id != firstGroup.id &&
            container.read(messagesForGroupProvider(group!.id)).any(
                  (message) =>
                      message.isUser &&
                      message.text.contains('ANDROID_PARALLEL_OK'),
                );
      });
      final secondGroup = container.read(currentGroupProvider)!;
      final controller = container.read(chatControllerProvider);
      await controller.selectGroup(firstGroup);
      // The send button protects the previous tap, even across group changes.
      await tester.pump(kDoubleTapTimeout);
      final stop = find.byKey(const ValueKey('chat-input-stop-icon'));
      await waitFor(tester, () => stop.hitTestable().evaluate().isNotEmpty);
      await tester.tap(stop);
      await waitFor(tester, () {
        return container.read(messagesForGroupProvider(firstGroup.id)).any(
              (message) =>
                  message.isAssistant &&
                  message.status == MessageStatus.interrupted,
            );
      });
      await controller.selectGroup(secondGroup);
      await tester.pump(const Duration(milliseconds: 300));
      await waitFor(tester, () => hasReply('ANDROID_PARALLEL_OK'));
      await savedGroups
          .writeAsString(jsonEncode([firstGroup.id, secondGroup.id]));
      await report.writeAsString(
          'PASS settings, real text, structured question, and scoped stop');
    } catch (_) {
      await report.writeAsString('FAIL $stage');
      rethrow;
    } finally {
      if (restoreKey != null) await restoreKey();
    }
  });
}

Future<void> waitFor(WidgetTester tester, bool Function() ready,
    {Duration timeout = const Duration(seconds: 55)}) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(ready(), isTrue);
}
