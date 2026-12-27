import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:ai_chat/main.dart' as app;
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/dsh_connection_providers.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_card.dart';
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
    try {
      final restoring = await resume.exists();
      if (restoring) await resume.delete();
      final key = restoring ? '' : (await credential.readAsString()).trim();
      if (!restoring) await credential.delete();
      app.main();
      stage = 'open settings';
      await waitFor(tester, () => find.byType(ChatPage).evaluate().isNotEmpty);
      final chat = tester.element(find.byType(ChatPage));
      final container = ProviderScope.containerOf(chat, listen: false);
      unawaited(Navigator.of(chat).push<void>(
        MaterialPageRoute(builder: (_) => const SettingsPage()),
      ));
      final embedded = find.text('端内 DSH');
      await waitFor(tester, () => embedded.evaluate().isNotEmpty);
      final apiKeySetting = find.text('DeepSeek API Key');
      await tester.ensureVisible(apiKeySetting);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(apiKeySetting);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField).last, key);
      final saveKey = find.widgetWithText(FilledButton, '保存');
      await tester.ensureVisible(saveKey);
      await tester.tap(saveKey);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.ensureVisible(embedded);
      await tester.tap(embedded);
      await tester.pump(const Duration(milliseconds: 500));
      stage = 'start and authenticate embedded host';
      await waitFor(tester, () => find.text('已验证').evaluate().isNotEmpty);
      if (restoring) {
        stage = 'restore both persisted conversations after force-stop';
        final ids =
            (jsonDecode(await savedGroups.readAsString()) as List).cast<int>();
        Navigator.of(tester.element(find.byType(SettingsPage))).pop();
        await tester.pump(const Duration(milliseconds: 500));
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
      final toggle =
          find.byKey(const ValueKey('settings-row-display-新对话使用 DSH'));
      await tester.ensureVisible(toggle);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
          find.descendant(of: toggle, matching: find.byType(InkWell)).last);
      expect(container.read(dshDefaultForNewChatsProvider), isTrue);
      Navigator.of(tester.element(find.byType(SettingsPage))).pop();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('新建对话'));
      await tester.pump(const Duration(milliseconds: 500));

      Future<void> send(String prompt) async {
        final field = find.byKey(const ValueKey('chat-input-field'));
        await tester.tap(field);
        await tester.pump();
        await tester.enterText(field, prompt);
        await tester.pump();
        expect(
          container.read(composerDocumentControllerProvider).exportPlainText(),
          prompt,
        );
        await tester.tap(find.byKey(const ValueKey('chat-input-send-button')));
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
      await tester.tap(find.byTooltip('新建对话'));
      await tester.pump(const Duration(milliseconds: 300));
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
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('chat-input-stop-icon')));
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
    }
  });
}

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 55)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(ready(), isTrue);
}
