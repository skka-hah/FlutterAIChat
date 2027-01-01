import 'dart:convert';

import '../../chat_message.dart';

/// Shared helpers for [ApiStyleAdapter] implementations.
///
/// These were originally private members of `ConfigurableHttpLLM`.
const String modelContextTypeKey = 'modelContextType';
const String assistantToolUseContextType = 'assistantToolUse';
const String userToolResultContextType = 'userToolResult';

String? normalizeText(dynamic value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}

ThinkTagExtraction extractThinkTaggedText(String value) {
  final matches = _thinkTagPattern.allMatches(value).toList(growable: false);
  if (matches.isEmpty) {
    return ThinkTagExtraction(content: normalizeText(value));
  }

  final reasoningBuffer = StringBuffer();
  for (final match in matches) {
    final reasoning = normalizeText(match.group(1));
    if (reasoning != null) {
      reasoningBuffer.write(reasoning);
    }
  }

  return ThinkTagExtraction(
    content: normalizeText(value.replaceAll(_thinkTagPattern, '')),
    reasoning: normalizeText(reasoningBuffer.toString()),
  );
}

class ThinkTagExtraction {
  const ThinkTagExtraction({this.content, this.reasoning});

  final String? content;
  final String? reasoning;
}

final RegExp _thinkTagPattern = RegExp(
  r'<think>([\s\S]*?)</think>',
  caseSensitive: false,
);

Map<String, dynamic>? decodeToolArguments(dynamic rawArguments) {
  if (rawArguments is Map) {
    return rawArguments.cast<String, dynamic>();
  }

  if (rawArguments is! String) {
    return null;
  }

  final encoded = rawArguments.trim();
  if (encoded.isEmpty) {
    return const <String, dynamic>{};
  }

  try {
    final decoded = jsonDecode(encoded);
    if (decoded is Map) {
      return decoded.cast<String, dynamic>();
    }
  } catch (_) {
    return null;
  }

  return null;
}

String? modelContextTypeOf(ChatMessage message) {
  final payload = message.payloadJson;
  if (payload == null) {
    return null;
  }
  return normalizeText(payload[modelContextTypeKey]);
}

String? toolNameOf(ChatMessage message) {
  final payload = message.payloadJson;
  if (payload == null) {
    return null;
  }
  return normalizeText(payload['toolName']);
}

String? providerCallIdOf(ChatMessage message) {
  final payload = message.payloadJson;
  if (payload == null) {
    return null;
  }
  return normalizeText(payload['providerCallId']);
}

Map<String, dynamic>? toolArgumentsOf(ChatMessage message) {
  final payload = message.payloadJson;
  if (payload == null) {
    return null;
  }
  return decodeToolArguments(payload['arguments']);
}

/// Inject the configured system prompt at the front if not already present.
List<ChatMessage> normalizeMessagesWithConfiguredSystemPrompt(
  List<ChatMessage> messages,
  String configuredSystemPrompt,
) {
  final normalizedMessages =
      messages.where((msg) => msg.text.trim().isNotEmpty ||
          (msg.role == MessageRole.user && msg.attachments.isNotEmpty)).toList();
  final trimmed = configuredSystemPrompt.trim();
  if (trimmed.isEmpty) {
    return normalizedMessages;
  }

  final alreadyPresent = normalizedMessages.any(
    (message) =>
        message.role == MessageRole.system && message.text.trim() == trimmed,
  );
  if (alreadyPresent) {
    return normalizedMessages;
  }

  return [
    ChatMessage(
      text: trimmed,
      role: MessageRole.system,
    ),
    ...normalizedMessages,
  ];
}

/// Recursively removes null values from a JSON map.
/// The SDK includes null fields; some providers reject unexpected keys.
Map<String, dynamic> cleanNullsFromJson(Map<String, dynamic> json) {
  final cleaned = <String, dynamic>{};
  for (final entry in json.entries) {
    if (entry.value == null) continue;
    if (entry.value is Map) {
      cleaned[entry.key] = cleanNullsFromJson(
        Map<String, dynamic>.from(entry.value as Map),
      );
    } else if (entry.value is List) {
      cleaned[entry.key] = (entry.value as List).map((item) {
        if (item is Map) return cleanNullsFromJson(Map<String, dynamic>.from(item));
        return item;
      }).toList();
    } else {
      cleaned[entry.key] = entry.value;
    }
  }
  return cleaned;
}

/// Normalizes aggregated text by trimming and returning null if empty.
String? normalizeAggregatedText(String value) {
  return value.trim().isEmpty ? null : value;
}
