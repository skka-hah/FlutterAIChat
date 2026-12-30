import 'package:flutter/widgets.dart' show StringCharacters;

/// The assistant's display name when the user has not set one.
const defaultAssistantDisplayName = '小伴';

/// Maximum number of visible characters in an assistant display name.
const maxAssistantDisplayNameLength = 24;

final _invalidNameCharacters = RegExp(
  r'[\x00-\x1f\x7f-\x9f\u061c\u200b\u200e\u200f\u2028-\u202e\u2060-\u206f\ud800-\udfff\ufeff]',
  unicode: true,
);

/// Validates a one-line label and resolves an empty name to the default.
String normalizeAssistantDisplayName(String raw) {
  if (_invalidNameCharacters.hasMatch(raw)) {
    throw ArgumentError('Assistant display name contains a control character');
  }
  final name = raw.trim();
  // Bound raw text as well as graphemes so a single combined character stays
  // suitable for device preferences and planner context.
  if (name.length > 512 ||
      name.characters.length > maxAssistantDisplayNameLength) {
    throw ArgumentError('Assistant display name is too long');
  }
  return name.isEmpty ? defaultAssistantDisplayName : name;
}
