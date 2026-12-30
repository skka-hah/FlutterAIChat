import 'dart:convert';

import 'package:yaml/yaml.dart';

/// Parsed metadata and body extracted from a `SKILL.md` file.
class SkillFrontmatterResult {
  /// Skill display name from frontmatter.
  final String name;

  /// Short user-facing description from frontmatter.
  final String description;

  /// Optional description of the authoring environment or dependencies.
  final String? compatibility;

  /// Whether the skill may be selected by the model.
  final bool modelInvocable;

  /// Whether the skill may be explicitly selected by the user.
  final bool userInvocable;

  /// Markdown body content after the frontmatter block.
  final String body;

  /// Offset of the body in the original decoded file, in UTF-16 code units.
  final int bodyOffset;

  const SkillFrontmatterResult({
    required this.name,
    required this.description,
    this.compatibility,
    required this.modelInvocable,
    required this.userInvocable,
    required this.body,
    required this.bodyOffset,
  });
}

/// Thrown when a skill file does not contain the expected frontmatter shape.
class SkillFrontmatterFormatException implements Exception {
  final String message;

  const SkillFrontmatterFormatException(this.message);

  @override
  String toString() => 'SkillFrontmatterFormatException: $message';
}

class SkillFrontmatterParser {
  static const maxFrontmatterBytes = 16 * 1024;
  static final _delimiter = RegExp(r'^---[ \t]*\r?$', multiLine: true);

  const SkillFrontmatterParser();

  SkillFrontmatterResult parse(String source) {
    final trimmed = source.trimLeft();
    final opening = _delimiter.matchAsPrefix(trimmed);
    if (opening == null) {
      throw const SkillFrontmatterFormatException('Missing frontmatter block.');
    }

    final remainder = trimmed.substring(opening.end);
    final closing = _delimiter.firstMatch(remainder);
    if (closing == null) {
      throw const SkillFrontmatterFormatException(
          'Unclosed frontmatter block.');
    }

    if (utf8.encode(trimmed.substring(0, opening.end + closing.end)).length >
        maxFrontmatterBytes) {
      throw const SkillFrontmatterFormatException('Frontmatter too large.');
    }
    final frontmatterText = remainder.substring(0, closing.start).trim();
    final bodySource = remainder.substring(closing.end);
    final body = bodySource.trimLeft();

    final dynamic decoded;
    try {
      decoded = loadYaml(frontmatterText);
    } on YamlException catch (error) {
      final location = error.span?.start;
      final position = location == null
          ? ''
          : ' at line ${location.line + 1}, column ${location.column + 1}';
      throw SkillFrontmatterFormatException(
        'Invalid YAML frontmatter$position.',
      );
    }
    if (decoded is! YamlMap) {
      throw const SkillFrontmatterFormatException(
        'Frontmatter must decode to a map.',
      );
    }

    final name = decoded['name']?.toString().trim() ?? '';
    if (name.isEmpty) {
      throw const SkillFrontmatterFormatException('Missing name.');
    }

    final description = decoded['description']?.toString().trim() ?? '';
    if (description.isEmpty) {
      throw const SkillFrontmatterFormatException('Missing description.');
    }

    final compatibility = decoded['compatibility'];
    return SkillFrontmatterResult(
      name: name,
      description: description,
      compatibility: compatibility is String && compatibility.trim().isNotEmpty
          ? compatibility.trim()
          : null,
      modelInvocable: !_readFlag(decoded, 'disable-model-invocation', false),
      userInvocable: _readFlag(decoded, 'user-invocable', true),
      body: body,
      bodyOffset: source.length - body.length,
    );
  }

  bool _readFlag(YamlMap input, String key, bool defaultValue) {
    if (!input.containsKey(key)) return defaultValue;
    return switch (input[key]?.toString().trim().toLowerCase()) {
      'true' || 'yes' || 'on' || '1' => true,
      'false' || 'no' || 'off' || '0' => false,
      _ => throw SkillFrontmatterFormatException('Invalid boolean for $key.'),
    };
  }
}
