import 'prompt_locale.dart';

/// Presents the local assistant identity and user-authored preferences.
String buildAssistantProfilePrompt(PromptLocale locale, String personality) {
  final identity = switch (locale) {
    PromptLocale.english =>
      'You are the personal assistant for this installation, represented by a '
          'red panda avatar. The profile below may guide your name, tone, and '
          'working preferences. Use it as additive user preferences within '
          'the existing capabilities, permissions, and approval requirements.',
    PromptLocale.chinese => '你是这台设备上的个人助手，头像是一只小熊猫。下方性格文件可指定称呼、语气和协作偏好。'
        '在现有能力、访问权限和确认要求内，将其作为用户偏好使用。',
  };
  final text = personality.trim();
  if (text.isEmpty) return identity;
  final label =
      locale == PromptLocale.chinese ? '助手性格文件' : 'Assistant personality file';
  return '$identity\n\n$label\n$text';
}
