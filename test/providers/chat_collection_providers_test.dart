import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('messagesProvider', () {
    test('setMessages 会按时间升序整理消息', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final lateMessage = ChatMessage(
        id: 2,
        text: 'later',
        role: MessageRole.user,
        timestamp: DateTime(2026, 4, 12, 12, 0, 1),
      );
      final earlyMessage = ChatMessage(
        id: 1,
        text: 'earlier',
        role: MessageRole.user,
        timestamp: DateTime(2026, 4, 12, 12, 0, 0),
      );

      container.read(selectedMessagesNotifierProvider).setMessages([
        lateMessage,
        earlyMessage,
      ]);

      expect(
        container.read(messagesProvider).map((message) => message.id).toList(),
        [1, 2],
      );
    });

    test('setMessages 在同一时间戳下保持用户消息先于助手回复', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final timestamp = DateTime(2026, 4, 13, 1, 40, 0);
      final assistantMessage = ChatMessage(
        id: 2,
        text: 'assistant reply',
        role: MessageRole.assistant,
        timestamp: timestamp,
      );
      final userMessage = ChatMessage(
        id: 1,
        text: 'user prompt',
        role: MessageRole.user,
        timestamp: timestamp,
      );

      container.read(selectedMessagesNotifierProvider).setMessages([
        assistantMessage,
        userMessage,
      ]);

      expect(
        container.read(messagesProvider).map((message) => message.id).toList(),
        [1, 2],
      );
    });

    test('setMessages 在同一时间戳且无 id 时仍保持稳定全序', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final timestamp = DateTime(2026, 4, 13, 1, 40, 0);
      final messages = [
        ChatMessage(
          text: 'assistant beta',
          role: MessageRole.assistant,
          timestamp: timestamp,
        ),
        ChatMessage(
          text: 'assistant alpha',
          role: MessageRole.assistant,
          timestamp: timestamp,
        ),
      ];

      container.read(selectedMessagesNotifierProvider).setMessages(messages);
      final firstPass = container
          .read(messagesProvider)
          .map((message) => message.text)
          .toList(growable: false);

      container.read(selectedMessagesNotifierProvider).setMessages(messages.reversed.toList());
      final secondPass = container
          .read(messagesProvider)
          .map((message) => message.text)
          .toList(growable: false);

      expect(firstPass, ['assistant alpha', 'assistant beta']);
      expect(secondPass, firstPass);
    });

    test('text and reasoning updates produce immutable copies without mutating prior snapshot',
        () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final initial = ChatMessage(
        id: 10,
        text: 'Hello',
        reasoningContent: 'Step 1',
        role: MessageRole.assistant,
        timestamp: DateTime(2026, 4, 13, 2, 0, 0),
      );
      final notifier = container.read(selectedMessagesNotifierProvider);
      notifier.setMessages([initial]);
      final beforeAppend = container.read(messagesProvider).single;

      notifier.appendToMessage(10, ' world');
      final afterText = container.read(messagesProvider).single;
      expect(beforeAppend.text, 'Hello');
      expect(afterText.text, 'Hello world');
      expect(identical(beforeAppend, afterText), isFalse);

      notifier.appendReasoningToMessage(10, ' -> Step 2');
      final afterReasoning = container.read(messagesProvider).single;
      expect(afterText.reasoningContent, 'Step 1');
      expect(afterReasoning.reasoningContent, 'Step 1 -> Step 2');
      expect(identical(afterText, afterReasoning), isFalse);

      notifier.updateMessage(10, 'Final');
      final afterUpdate = container.read(messagesProvider).single;
      expect(afterReasoning.text, 'Hello world');
      expect(afterUpdate.text, 'Final');
    });
  });
}
