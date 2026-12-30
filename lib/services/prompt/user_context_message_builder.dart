import '../../models/chat_message.dart';
import '../../models/prompt/runtime_user_context_snapshot.dart';
import 'prompt_locale.dart';

class UserContextMessageBuilder {
  const UserContextMessageBuilder();

  /// Ephemeral boundary for same-conversation retrieval. It is only exposed
  /// when older history is missing and the history tool is available.
  String historyWindowReminder(int firstIncludedTurn, PromptLocale locale) {
    final text = locale == PromptLocale.chinese
        ? '本对话有较早的轮次未包含在当前上下文中。最近记录从轮次 $firstIncludedTurn 开始。'
            '仅在需要时回查，用户后来的修订优先。'
        : 'Some earlier turns in this conversation are outside the context. '
            'Recent history starts at turn $firstIncludedTurn. Look back only if '
            'needed and give later user corrections precedence.';
    return '<system-reminder>\n$text\n</system-reminder>';
  }

  /// Context that can precede replay without changing with each decision.
  List<ChatMessage> buildPrefixMessages({
    required RuntimeUserContextSnapshot snapshot,
  }) {
    final sections = <String>[
      'As you answer the user\'s questions, you can use the following context:',
      if (snapshot.agentsMdText.trim().isNotEmpty) ...[
        '',
        '# agentsMd',
        snapshot.agentsMdText.trim(),
      ],
      for (final section in snapshot.additionalSections)
        if (section.trim().isNotEmpty) ...['', section.trim()],
      '',
      'IMPORTANT: this context may or may not be relevant to your task.',
      'Do not mention this context unless it is actually relevant.',
    ];

    final messages = <ChatMessage>[
      ChatMessage(
        text: '<system-reminder>\n${sections.join('\n')}\n</system-reminder>',
        role: MessageRole.user,
        status: MessageStatus.completed,
      ),
    ];

    if (snapshot.skillsSectionText.trim().isNotEmpty) {
      messages.add(
        ChatMessage(
          text:
              '<system-reminder>\n${snapshot.skillsSectionText.trim()}\n</system-reminder>',
          role: MessageRole.user,
          status: MessageStatus.completed,
        ),
      );
    }

    return messages;
  }

  /// Standalone clock text can follow the original input or completed batch.
  String? buildClockReminder({
    required RuntimeUserContextSnapshot snapshot,
    required PromptLocale locale,
  }) {
    final time = snapshot.currentDateText.trim();
    if (time.isEmpty) return null;
    final guidance = switch (locale) {
      PromptLocale.english => 'Use the latest clock sample for current time.',
      PromptLocale.chinese => '当前时间以最近一次采样为准。',
    };
    return '<system-reminder>\n# planningClockSample\n$time\n$guidance\n</system-reminder>';
  }

  /// Recalled memory and any fresh clock sample follow transcript replay.
  ChatMessage? buildLiveReminder({
    required RuntimeUserContextSnapshot snapshot,
    String? memory,
    bool includeClock = true,
  }) {
    final time = includeClock ? snapshot.currentDateText.trim() : '';
    final recalled = memory?.trim() ?? '';
    if (time.isEmpty && recalled.isEmpty) return null;
    final sections = [
      if (time.isNotEmpty) '# currentDate\n$time',
      if (recalled.isNotEmpty) recalled,
    ];
    return ChatMessage(
      text: '<system-reminder>\n${sections.join('\n\n')}\n</system-reminder>',
      role: MessageRole.user,
      status: MessageStatus.completed,
    );
  }
}
