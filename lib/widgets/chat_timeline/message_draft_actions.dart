import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Prepare a new message in the selected session. No action submits a
/// request, rewrites history, or chooses a model on the user's behalf.
class MessageDraftActions {
  const MessageDraftActions(this.context, this.ref);

  final BuildContext context;
  final WidgetRef ref;

  /// Includes pending photos and structured command or speech input.
  bool get hasDraft {
    final document = ref.read(composerDocumentControllerProvider);
    return ref.read(textControllerProvider).text.isNotEmpty ||
        document.plainText.isNotEmpty ||
        document.nodes.isNotEmpty ||
        ref.read(composerAttachmentsProvider).isNotEmpty;
  }

  /// Fill an empty composer, checking again in case input preceded the tap.
  void start(String prompt) {
    if (hasDraft || !_canEdit()) return;
    _fill(prompt);
  }

  /// Prepare a continuation for review. Loading never sends or overwrites.
  Future<void> continueInterrupted(int turnId) async {
    final groupId = ref.read(currentGroupProvider)?.id;
    if (groupId == null) return;
    final editor = ref.read(textControllerProvider);
    ChatMessage? input;
    try {
      input = await ref
          .read(chatTurnRepositoryProvider)
          .continuationDraft(groupId, turnId);
    } catch (_) {
      // A missing or deleted task cannot be resumed safely.
    }
    if (!context.mounted ||
        !identical(editor, ref.read(textControllerProvider)) ||
        ref.read(currentGroupProvider)?.id != groupId) {
      return;
    }
    if (input == null) {
      _notice('无法恢复这条任务');
      return;
    }
    edit(input);
  }

  /// Reuse the user's original message with its stored media references.
  void edit(ChatMessage message) {
    if (!message.isUser || !_canEdit()) return;
    if (hasDraft) {
      _notice('输入框里还有草稿，先处理草稿再重新编辑');
      return;
    }
    if (message.attachments.isNotEmpty) {
      if (!ref.read(chatBackendCapabilitiesProvider).canAttachFiles) {
        _notice('当前会话不支持重新发送附件');
        return;
      }
      ref.read(composerAttachmentsProvider.notifier).state =
          List.of(message.attachments);
    }
    _fill(message.text);
  }

  /// Quote only the rendered text selected by the reader. Keep the draft and photos.
  void quote(String selection) {
    final body = selection.trim();
    if (body.isEmpty) return;
    if (!_canEdit()) return;
    final quote = body.split('\n').map((line) => '> $line').join('\n');
    _fill('$quote\n\n${ref.read(textControllerProvider).text}');
  }

  /// Explicitly insert text from an interactive Answer UI control into the
  /// composer draft without overwriting existing user text or auto-sending.
  void insertDraft(String text) {
    final body = text.trim();
    if (body.isEmpty || !_canEdit()) return;
    final existing = ref.read(textControllerProvider).text;
    final next = existing.trim().isEmpty ? body : '$existing\n$body';
    _fill(next);
  }

  bool _canEdit() {
    if (ref.read(voiceInputControllerProvider)?.state.isSessionActive ?? false) {
      _notice('请先结束语音输入');
      return false;
    }
    return true;
  }

  void _fill(String text) {
    ref.read(textControllerProvider).value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    ref.read(composerDocumentControllerProvider).setPlainText(text);
    ref.read(activeComposerDraftProvider).flushSave();
    ref.read(focusNodeProvider).requestFocus();
  }

  void _notice(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ));
  }
}
