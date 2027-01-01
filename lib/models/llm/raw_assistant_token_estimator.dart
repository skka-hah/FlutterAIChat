import 'dart:convert';

/// Estimates the size of replayed assistant content and tool arguments.
/// Ignore unknown metadata and fields that adapters omit during replay.
class RawAssistantTokenEstimator {
  const RawAssistantTokenEstimator();

  int estimate(Map<String, dynamic> rawJson) {
    var chars = _contentChars(rawJson['content']) +
        _length(rawJson['reasoning_content']) +
        _length(rawJson['reasoning']) +
        _length(rawJson['thinking']);

    final toolCalls = rawJson['tool_calls'];
    if (toolCalls is List) {
      for (final call in toolCalls.whereType<Map>()) {
        final function = call['function'];
        if (function is Map) chars += _length(function['arguments']);
      }
    }

    // Responses replays output_text and function calls, not reasoning summaries.
    final output = rawJson['output'];
    if (output is List) {
      for (final item in output.whereType<Map>()) {
        switch (item['type']) {
          case 'message':
            chars += _contentChars(item['content'], outputTextOnly: true);
          case 'function_call':
            chars += _length(item['arguments']);
        }
      }
    }

    // Gemini replays model parts including text, thoughts, signatures, and
    // functionCall arguments.
    final parts = rawJson['parts'];
    if (parts is List) {
      for (final part in parts.whereType<Map>()) {
        chars += _length(part['text']) + _length(part['thoughtSignature']);
        final functionCall = part['functionCall'];
        if (functionCall is Map) {
          chars += _length(functionCall['name']);
          final args = functionCall['args'];
          if (args is Map) chars += jsonEncode(args).length;
        }
      }
    }

    return chars ~/ 4;
  }

  int _contentChars(Object? content, {bool outputTextOnly = false}) {
    if (content is! List) return outputTextOnly ? 0 : _length(content);
    var chars = 0;
    for (final part in content.whereType<Map>()) {
      if (outputTextOnly) {
        if (part['type'] == 'output_text') chars += _length(part['text']);
        continue;
      }
      // Anthropic replays complete blocks, including structured tool inputs.
      chars += _length(part['text'] ?? part['content']);
      switch (part['type']) {
        case 'tool_use':
          final input = part['input'];
          if (input is Map) chars += jsonEncode(input).length;
        case 'thinking':
          chars += _length(part['thinking']) + _length(part['signature']);
        case 'redacted_thinking':
          chars += _length(part['data']);
      }
    }
    return chars;
  }

  int _length(Object? text) => text is String ? text.length : 0;
}
