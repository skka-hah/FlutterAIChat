import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_timeline/message_draft_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      'recovery respects attachments and drafts, then prepares an editable message without sending',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final group = await storage.insertGroup(ChatGroup(title: '备课'));
    final turns = ChatTurnRepository(storage);
    final id = await turns.createTurn(ChatTurn(
        groupId: group, status: ChatTurnStatus.running, userInput: '准备教案'));
    final events = ChatEventRepository(storage);
    await events.appendUserMessage(
        turnId: id,
        groupId: group,
        content: '准备教案',
        attachments: [
          ChatAttachment.image(
              localId: 'diagram',
              fileName: 'image.png',
              mimeType: 'image/png',
              status: ChatAttachmentStatus.ready,
              localPath: '/workspaces/notes/image.png'),
        ]);
    await events.appendUserInteractionResult(
        turnId: id,
        groupId: group,
        response: const AskUserQuestionResponse(
            answersByQuestionId: {'age': '小学三年级'}),
        content: '小学三年级');
    await turns.interruptAbandonedTurns();
    final interrupted = (await storage.getMessagesByGroup(group)).single;
    var allowAttachments = false;
    final scope = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(storage),
      voiceInputControllerProvider.overrideWithValue(null),
      chatBackendCapabilitiesProvider.overrideWith(
          (_) => ChatBackendCapabilities(canAttachFiles: allowAttachments)),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(group);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Consumer(
                builder: (context, ref, _) => FinalResponseBlock(
                      title: '中断',
                      text: interrupted.text,
                      components: false,
                      onContinueInterrupted: () =>
                          MessageDraftActions(context, ref).continueInterrupted(
                              interrupted.payloadJson!['agentTurnId'] as int),
                    )),
          )),
    ));
    Future<void> resume() async {
      await tester.tap(find.byTooltip('准备继续上次任务'));
      await tester.pumpAndSettle();
    }

    final editor = scope.read(textControllerProvider);
    await resume();
    expect(editor.text, isEmpty);
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    allowAttachments = true;
    scope.invalidate(chatBackendCapabilitiesProvider);
    editor.text = '尚未发送的草稿';
    await resume();
    expect(editor.text, '尚未发送的草稿');
    expect(scope.read(composerAttachmentsProvider), isEmpty);
    editor.clear();
    await resume();
    expect(editor.text, contains('准备教案'));
    expect(editor.text, contains('小学三年级'));
    expect(scope.read(composerAttachmentsProvider).single.localId, 'diagram');
    expect(await turns.getTurnsByGroup(group), hasLength(1));
    expect(await storage.getMessagesByGroup(group), hasLength(1));
  });
}
