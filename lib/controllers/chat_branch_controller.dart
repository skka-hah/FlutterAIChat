import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../models/chat_message.dart';
import '../providers/chat_providers.dart';
import '../storage/local_chat_history.dart';
import '../storage/question_answer_deletion.dart';
import '../utils/logger.dart';

/// Captures only a visible, idle, local question with a final answer marker.
final chatBranchControllerProvider = Provider<ChatBranchController>(
  ChatBranchController._,
);

/// Snapshot the body and IDs separately because a timeline row can mutate.
typedef ChatBranchSource = ({
  /// Selection changes invalidate the preview even after switching back.
  int generation,

  /// Original local session. The title is only shown in the preview.
  int groupId,
  String title,

  /// The exact row objects, persisted IDs and unmodified text at selection.
  VisibleQuestionAndAnswer pair,
  int questionId,
  int answerId,
  int turnId,
  String question,
  String answer,
});

/// A verified draft can only open while its exact selection is still current.
class ChatBranchDraft {
  ChatBranchDraft._(this._owner, this._source, this._text);
  final ChatBranchController _owner;
  final ChatBranchSource _source;
  final String _text;

  /// Return a recoverable explanation if the destination could not be used.
  Future<String?> open() => _owner._open(_source, _text);
}

/// Reasons a source cannot seed a branch and whether verification can retry.
enum ChatBranchIssue {
  changed('原问答已变化，请重新选择'),
  unsupported('这组问答包含工具步骤，请选择一组普通问答。'),
  unsupportedHistory('这组问答的记录不完整或经过接续，请另选一组普通问答。'),
  readFailed('无法核实这组问答，请重试。');

  const ChatBranchIssue(this.message);

  /// Explanation shown with the branch preview.
  final String message;
}

/// A checked draft or the reason the current selection cannot be used.
typedef ChatBranchPreparation = ({
  ChatBranchDraft? draft,
  ChatBranchIssue? issue
});

/// Verify ownership before navigation. A branch is an unsent, local input,
/// never a copied turn, execution, approval, attachment or history snapshot.
class ChatBranchController {
  ChatBranchController._(this._ref) {
    _ref.listen(currentGroupProvider, (_, __) => _generation++);
  }

  final Ref _ref;
  int _generation = 0;

  String? _conversationRestriction(ChatGroup? group) {
    if (group == null ||
        group.id == null ||
        !group.isLocal ||
        _ref.read(chatSessionBackendRegistryProvider).availability(group) !=
            ChatBackendAvailability.ready) {
      return '适用于已保存的本地对话';
    }
    if (_ref.read(chatSendStateProvider).isGenerating) return '请等当前任务结束';
    return null;
  }

  /// Explains the disabled action without reading hidden history.
  String get unavailableReason =>
      _conversationRestriction(_ref.read(currentGroupProvider)) ??
      '需要一组可核实的已完成问答';

  /// Only a candidate for preview. Persisted ownership is checked on submit.
  ChatBranchSource? capture(ChatMessage question) {
    final group = _ref.read(currentGroupProvider);
    if (!question.isUser ||
        question.status != MessageStatus.completed ||
        question.text.trim().isEmpty ||
        !LocalChatHistory.startsTurn(question) ||
        _conversationRestriction(group) != null) {
      return null;
    }
    final pair =
        _ref.read(selectedMessagesNotifierProvider).removablePair(question);
    final turn = pair?.answer.payloadJson?['agentTurnId'];
    if (pair == null || turn is! int || pair.answer.text.trim().isEmpty) {
      return null;
    }
    return (
      generation: _generation,
      groupId: group!.id!,
      title: group.title,
      pair: pair,
      questionId: question.id!,
      answerId: pair.answer.id!,
      turnId: turn,
      question: question.text,
      answer: pair.answer.text,
    );
  }

  /// Checks immediate eligibility for the opened preview, without loading the
  /// whole conversation or writing any state.
  Future<ChatBranchIssue?> checkSource(ChatBranchSource source) async {
    if (capture(source.pair.question) != source) {
      return ChatBranchIssue.changed;
    }
    try {
      final store = _ref.read(databaseProvider);
      final group = await store.getGroupById(source.groupId);
      if (group == null || group.id != source.groupId || !group.isLocal) {
        return ChatBranchIssue.changed;
      }
      final turn = await store.getTurn(source.turnId);
      if (turn == null ||
          turn.groupId != source.groupId ||
          turn.userInput != source.question) {
        return ChatBranchIssue.changed;
      }
      final steps = await store.getTurnSteps(source.turnId);
      if (capture(source.pair.question) != source) {
        return ChatBranchIssue.changed;
      }
      if (steps.isNotEmpty || turn.toolCallCount != 0) {
        return ChatBranchIssue.unsupported;
      }
      if (!ownsPlainQuestionAndAnswer(
        turn: turn,
        events: await store.getEventsByTurn(source.turnId),
        groupId: source.groupId,
        questionId: source.questionId,
        answer: source.pair.answer,
      )) {
        return ChatBranchIssue.unsupportedHistory;
      }
      return capture(source.pair.question) == source
          ? null
          : ChatBranchIssue.changed;
    } catch (_) {
      Logger.w('ChatBranch', 'Could not verify the source turn');
      return ChatBranchIssue.readFailed;
    }
  }

  /// Rechecks eligibility when the user explicitly applies their selection.
  Future<ChatBranchPreparation> prepare(
      ChatBranchSource source, String text) async {
    if (text.trim().isEmpty) {
      return (draft: null, issue: ChatBranchIssue.changed);
    }
    final issue = await checkSource(source);
    if (issue != null) return (draft: null, issue: issue);
    return (draft: ChatBranchDraft._(this, source, text), issue: null);
  }

  Future<String?> _open(ChatBranchSource source, String text) async {
    if (capture(source.pair.question) != source) return '原问答已变化，请重新选择';
    if (_ref.read(composerDraftStoreProvider).hasUnassignedInput) {
      return '新对话里还有未发送的草稿，已保留原稿';
    }
    if (_ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
        false) {
      return '请先结束语音输入';
    }
    // Pin the exact local draft even when a different backend is the default.
    final target =
        ChatGroup(title: '新对话 ${_ref.read(groupsProvider).length + 1}');
    try {
      await _ref.read(chatControllerProvider).selectGroup(target);
      if (!identical(_ref.read(currentGroupProvider), target) ||
          target.id != null ||
          _generation != source.generation + 1) {
        return '当前对话已变化，未填入分支草稿';
      }
      final editor = _ref.read(activeComposerDraftProvider);
      if (editor.hasContent ||
          (_ref.read(voiceInputControllerProvider)?.state.isSessionActive ??
              false)) {
        return '输入框里已有新内容，已保留原稿';
      }
      editor.text.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      editor.document.setPlainText(text);
      _ref.read(focusNodeProvider).requestFocus();
      return null;
    } catch (_) {
      Logger.w('ChatBranch', 'Could not open a local branch draft');
      return '未能新建分支，请重试';
    }
  }
}
