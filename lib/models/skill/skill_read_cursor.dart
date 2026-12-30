import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Cursor for the unread text in the same installed Skill file.
class SkillReadCursor {
  const SkillReadCursor({
    required this.filePath,
    required this.characterOffset,
    required this.contentHash,
  });

  static const payloadKey = 'readContinuation';
  static const offsetArgument = 'character_offset';
  static const hashArgument = 'content_sha256';
  static const pageCharacters = 6000;

  final String filePath;

  /// Number of UTF-16 code units preceding the next unread character.
  final int characterOffset;

  /// SHA-256 of the decoded file text to detect changes between pages.
  final String contentHash;

  static String hash(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  /// Checks that a supplied offset does not split a UTF-16 surrogate pair.
  static bool isCharacterBoundary(String text, int offset) {
    if (offset < 0 || offset > text.length) return false;
    if (offset == text.length) return true;
    final next = text.codeUnitAt(offset);
    return next < 0xdc00 || next > 0xdfff;
  }

  /// Keeps the page boundary between complete Unicode characters.
  static int endOffset(String text, int start, int length) {
    final end = (start + length).clamp(start, text.length);
    return end > start && !isCharacterBoundary(text, end) ? end - 1 : end;
  }

  static SkillReadCursor? tryFromJson(Object? value) {
    if (value
        case {
          'file_path': final String path,
          offsetArgument: final int offset,
          hashArgument: final String hash,
        } when path.isNotEmpty && offset >= 0 && _validHash.hasMatch(hash)) {
      return SkillReadCursor(
        filePath: path,
        characterOffset: offset,
        contentHash: hash,
      );
    }
    return null;
  }

  static final _validHash = RegExp(r'^[0-9a-f]{64}$');

  Map<String, Object> toJson() => {
        'file_path': filePath,
        offsetArgument: characterOffset,
        hashArgument: contentHash,
      };
}
