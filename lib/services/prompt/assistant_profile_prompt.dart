import 'dart:convert';

import '../../models/assistant_display_name.dart';
import 'prompt_locale.dart';

/// Presents the local assistant identity and user-authored preferences.
String buildAssistantProfilePrompt(
  PromptLocale locale,
  String personality, {
  String displayName = defaultAssistantDisplayName,
}) {
  final quotedName = jsonEncode(displayName)
      .replaceAll('<', r'\u003c')
      .replaceAll('>', r'\u003e');
  final identity = switch (locale) {
    PromptLocale.english =>
      'You are the personal assistant for this installation, represented by a '
          'red panda avatar. Your configured display name is $quotedName. '
          'Use it as a name when referring to yourself. The profile below '
          'guides your tone and working preferences. Use it as additive user '
          'preferences within existing capabilities, permissions, and approval '
          'requirements.',
    PromptLocale.chinese =>
      '你是这台设备上的个人助手，头像是一只小熊猫。你的显示名称为 $quotedName，自称时使用这个名字。'
          '下方性格文件可指定语气和协作偏好。'
          '在现有能力、访问权限和确认要求内，将其作为用户偏好使用。',
  };
  final text = personality.trim();
  if (text.isEmpty) return identity;
  final label =
      locale == PromptLocale.chinese ? '助手性格文件' : 'Assistant personality file';
  return '$identity\n\n$label\n$text';
}
