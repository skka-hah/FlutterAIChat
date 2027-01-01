import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:ai_chat/storage/question_answer_deletion.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// 消息列表提供者
/// Timeline messages and live updates for one conversation.
final messagesForGroupProvider =
    StateNotifierProvider.family<MessagesNotifier, List<ChatMessage>, int?>(
        (ref, groupId) {
  return MessagesNotifier(ref, groupId);
});

final messagesProvider = Provider<List<ChatMessage>>((ref) {
  return ref
      .watch(messagesForGroupProvider(ref.watch(currentGroupProvider)?.id));
});

/// A detached page belongs only to the current reader. The live tail remains
/// available to execution, pending interactions, notifications and the drawer.
final readingWindowProvider = StateProvider<HistoryWindow?>((ref) {
  ref.watch(currentGroupProvider.select((group) => group?.id));
  return null;
});

/// Message rows shown in the timeline, in chronological order.
final visibleMessagesProvider = Provider<List<ChatMessage>>((ref) {
  return ref.watch(readingWindowProvider)?.messages ??
      ref.watch(messagesProvider);
});

/// Invalidates open file catalogs when an older attachment is removed.
final removedAttachmentRevisionProvider =
    StateProvider.family<int, int>((ref, groupId) => 0);

final selectedMessagesNotifierProvider = Provider<MessagesNotifier>((ref) {
  return ref.watch(
      messagesForGroupProvider(ref.watch(currentGroupProvider)?.id).notifier);
});

/// Exact visible records offered for removal. Revalidate after confirmation
/// because pagination or a turn update can replace either row in the meantime.
typedef VisibleQuestionAndAnswer = ({ChatMessage question, ChatMessage answer});

class MessagesNotifier extends StateNotifier<List<ChatMessage>> {
  final Ref _ref;
  final int? _groupId;
  bool _deletingPair = false;

  MessagesNotifier(this._ref, this._groupId) : super([]);

  List<ChatMessage> _sorted(List<ChatMessage> messages) {
    final next = [...messages]..sort(compareChatMessagesForTimeline);
    return next;
  }

  void setMessages(List<ChatMessage> messages) {
    state = _sorted(messages);
  }

  void addMessage(ChatMessage message) {
    state = _sorted([...state, message]);
  }

  void insertMessages(int index, List<ChatMessage> messages) {
    final newList = [...state];
    newList.insertAll(index, messages);
    state = _sorted(newList);
  }

  void updateMessage(int id, String text) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final newList = [...state];
      newList[index] = state[index].copyWith(text: text);
      state = newList;
    }
  }

  void appendToMessage(int id, String text) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final current = state[index];
      final newList = [...state];
      newList[index] = current.copyWith(text: '${current.text}$text');
      state = newList;
    }
  }

  void appendReasoningToMessage(int id, String reasoning) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final current = state[index];
      final newList = [...state];
      newList[index] = current.copyWith(
        reasoningContent: '${current.reasoningContent ?? ''}$reasoning',
      );
      state = newList;
    }
  }

  void updateMessageStatus(int id, MessageStatus status) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final newList = [...state];
      newList[index] = state[index].copyWith(status: status);
      state = newList;
    }
  }

  void replaceMessage(ChatMessage updatedMessage) {
    final index =
        state.indexWhere((message) => message.id == updatedMessage.id);
    if (index == -1) {
      return;
    }

    final previous = state[index];
    final newList = [...state];
    newList[index] = updatedMessage;
    state = previous.timestamp == updatedMessage.timestamp &&
            previous.id == updatedMessage.id
        ? newList
        : _sorted(newList);
  }

  void deleteMessageById(int id) {
    final index = state.indexWhere((message) => message.id == id);
    if (index == -1) {
      return;
    }

    final newList = [...state]..removeAt(index);
    state = newList;
  }

  /// Only a local question and its adjacent plain reply can be removed as
  /// a pair. In particular, a tool event or another user input is not a reply.
  VisibleQuestionAndAnswer? removablePair(ChatMessage selected) {
    final group = _ref.read(currentGroupProvider);
    if (group == null ||
        _groupId == null ||
        group.id != _groupId ||
        !group.isLocal ||
        !_canDelete()) {
      return null;
    }
    final rows = _ref.read(readingWindowProvider)?.messages ?? state;
    final index = rows.indexOf(selected);
    final first = selected.isUser ? index : index - 1;
    if (first < 0 || first + 1 >= rows.length) return null;
    final question = rows[first];
    final answer = rows[first + 1];
    if (!isPlainQuestionAndAnswer(question, answer)) {
      return null;
    }
    return (question: question, answer: answer);
  }

  bool _canDelete() {
    final groupId = _groupId;
    return mounted &&
        groupId != null &&
        _ref.read(agentRunManagerProvider).mainTurnForGroup(groupId) == null &&
        _ref.read(chatSendStateForGroupProvider(groupId)).phase ==
            ChatSendPhase.idle;
  }

  /// Remove the confirmed rows from both views only after storage succeeds.
  Future<bool> deleteMessagePair(VisibleQuestionAndAnswer pair) async {
    final groupId = _groupId;
    final storage = _ref.read(databaseProvider);
    if (_deletingPair ||
        groupId == null ||
        storage is! LocalChatHistory ||
        removablePair(pair.question) != pair) {
      return false;
    }
    final deleted = {pair.question.id!, pair.answer.id!};
    _deletingPair = true;
    try {
      final committed = await storage.deletePlainQuestionAndAnswer(
        groupId: groupId,
        questionId: pair.question.id!,
        answerId: pair.answer.id!,
        canDelete: () => _canDelete() && removablePair(pair.question) == pair,
      );
      if (!committed || !mounted) return committed;
      if (pair.question.attachments.isNotEmpty ||
          pair.answer.attachments.isNotEmpty) {
        _ref.read(removedAttachmentRevisionProvider(groupId).notifier).state++;
      }
      _removeDeletedPair(groupId, deleted);
      return true;
    } catch (_) {
      Logger.w(
          'MessagesNotifier', 'Could not delete a saved question and answer');
      return false;
    } finally {
      _deletingPair = false;
    }
  }

  void _removeDeletedPair(int groupId, Set<int> deleted) {
    final unread = _ref.read(unreadConversationResultIdProvider(groupId));
    if (unread != null && deleted.contains(unread)) {
      _ref.read(chatReadingPositionProvider).acknowledgeResult(groupId, unread);
    }
    final window = _ref.read(currentGroupProvider)?.id == groupId
        ? _ref.read(readingWindowProvider)
        : null;
    if (window != null) {
      final remaining =
          window.messages.where((m) => !deleted.contains(m.id)).toList();
      _ref.read(readingWindowProvider.notifier).state = remaining.isEmpty
          ? null
          : (
              messages: remaining,
              hasOlder: window.hasOlder,
              hasNewer: window.hasNewer
            );
    }
    state = state.where((m) => !deleted.contains(m.id)).toList();
    final catalog = _ref.read(groupsProvider.notifier);
    catalog.setGroups([..._ref.read(groupsProvider)]);
  }

  void clearMessages() {
    state = [];
  }
}

// 聊天分组提供者
final groupsProvider =
    StateNotifierProvider<GroupsNotifier, List<ChatGroup>>((ref) {
  return GroupsNotifier();
});

class GroupsNotifier extends StateNotifier<List<ChatGroup>> {
  GroupsNotifier() : super([]);

  void setGroups(List<ChatGroup> groups) {
    state = groups;
  }

  void addGroup(ChatGroup group) {
    state = [...state, group];
  }
}

// 当前分组提供者
final currentGroupProvider = StateProvider<ChatGroup?>((ref) => null);

// 当前 session runtime（草稿或已落库）的单一事实源。
final currentSessionRuntimeConfigProvider =
    StateProvider<SessionRuntimeConfig?>((ref) => null);

// 系统提示词提供者
final systemPromptProvider = StateProvider<String?>((ref) => null);

final toolWorkflowExpansionProvider =
    StateNotifierProvider<ToolWorkflowExpansionNotifier, Map<String, String>>(
        (ref) {
  return ToolWorkflowExpansionNotifier();
});

class ToolWorkflowExpansionNotifier extends StateNotifier<Map<String, String>> {
  ToolWorkflowExpansionNotifier() : super(const {});

  void toggleExpandedStep({
    required String turnId,
    required String stepId,
  }) {
    final currentStepId = state[turnId];
    if (currentStepId == stepId) {
      final nextState = Map<String, String>.from(state)..remove(turnId);
      state = nextState;
      return;
    }

    state = {
      ...state,
      turnId: stepId,
    };
  }

  void clearTurn(String turnId) {
    if (!state.containsKey(turnId)) {
      return;
    }
    final nextState = Map<String, String>.from(state)..remove(turnId);
    state = nextState;
  }
}

String? resolveWorkflowExpandedStepId({
  required String turnId,
  required List<ToolWorkflowStep> steps,
  required String? manualExpandedStepId,
}) {
  for (final step in steps) {
    if (step.status == ToolWorkflowStepStatus.failed) {
      return step.stepId;
    }
  }

  for (final step in steps) {
    if (step.status == ToolWorkflowStepStatus.awaitingConfirmation ||
        step.status == ToolWorkflowStepStatus.running) {
      return step.stepId;
    }
  }

  if (manualExpandedStepId == null) {
    return null;
  }

  final matched = steps.where((step) => step.stepId == manualExpandedStepId);
  if (matched.isEmpty) {
    return null;
  }

  return manualExpandedStepId;
}
