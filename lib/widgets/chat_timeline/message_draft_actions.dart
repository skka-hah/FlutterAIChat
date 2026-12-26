import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/widgets/inline_components/component_markdown.dart';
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

  /// Keep an existing question and any photos below a readable Markdown quote.
  void quote(String answer) {
    if (!_canEdit()) return;
    final body = readableAnswer(answer).trim();
    if (body.isEmpty) return;
    final quote = body.split('\n').map((line) => '> $line').join('\n');
    _fill('$quote\n\n${ref.read(textControllerProvider).text}');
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
