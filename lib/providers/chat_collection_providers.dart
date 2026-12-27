import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/storage/local_chat_history.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// 消息列表提供者
/// Timeline messages and live updates for one conversation.
final messagesForGroupProvider =
    StateNotifierProvider.family<MessagesNotifier, List<ChatMessage>, int?>(
        (ref, groupId) {
  return MessagesNotifier(ref);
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

final selectedMessagesNotifierProvider = Provider<MessagesNotifier>((ref) {
  return ref.watch(
      messagesForGroupProvider(ref.watch(currentGroupProvider)?.id).notifier);
});

class MessagesNotifier extends StateNotifier<List<ChatMessage>> {
  final Ref _ref;

  MessagesNotifier(this._ref) : super([]);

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
      final message = state[index];
      message.text = text;
      state = _sorted(state);
    }
  }

  void appendToMessage(int id, String text) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final message = state[index];
      message.appendText(text);
      state = _sorted(state);
    }
  }

  void appendReasoningToMessage(int id, String reasoning) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final message = state[index];
      message.appendReasoning(reasoning);
      state = _sorted(state);
    }
  }

  void updateMessageStatus(int id, MessageStatus status) {
    final index = state.indexWhere((message) => message.id == id);
    if (index != -1) {
      final message = state[index].copyWith(status: status);
      final newList = [...state];
      newList[index] = message;
      state = _sorted(newList);
    }
  }

  void replaceMessage(ChatMessage updatedMessage) {
    final index =
        state.indexWhere((message) => message.id == updatedMessage.id);
    if (index == -1) {
      return;
    }

    final newList = [...state];
    newList[index] = updatedMessage;
    state = _sorted(newList);
  }

  void deleteMessageById(int id) {
    final index = state.indexWhere((message) => message.id == id);
    if (index == -1) {
      return;
    }

    final newList = [...state]..removeAt(index);
    state = newList;
  }

  /// Delete the selected pair from the displayed page and any overlapping tail.
  void deleteMessagePair(int index) {
    final window = _ref.read(readingWindowProvider);
    final newList = [...(window?.messages ?? state)];
    final indexMessage = newList[index];
    ChatMessage? userMessage, aiMessage;

    if (indexMessage.isUser) {
      userMessage = newList[index];
      if (index < newList.length - 1) {
        aiMessage = newList[index + 1];
      }
    } else {
      aiMessage = newList[index];
      if (index > 0) {
        userMessage = newList[index - 1];
      }
    }

    if (userMessage != null && aiMessage != null) {
      newList.remove(aiMessage);
      newList.remove(userMessage);
      if (window == null) {
        state = newList;
      } else {
        _ref.read(readingWindowProvider.notifier).state = newList.isEmpty
            ? null
            : (
                messages: newList,
                hasOlder: window.hasOlder,
                hasNewer: window.hasNewer
              );
        final deleted = {userMessage.id, aiMessage.id}..remove(null);
        state = state.where((m) => !deleted.contains(m.id)).toList();
      }

      final dbHelper = _ref.read(databaseProvider);
      if (userMessage.id != null) {
        dbHelper.deleteMessage(userMessage.id!);
      }
      if (aiMessage.id != null) {
        dbHelper.deleteMessage(aiMessage.id!);
      }
    }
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
