import 'dart:convert';

import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/artifact/runtime_artifact_preview.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';

/// Parses runtime-only artifact previews from raw streamed tool-call arguments.
class RuntimeArtifactPreviewParser {
  const RuntimeArtifactPreviewParser();

  /// Recognize an artifact without decoding its potentially large arguments.
  static bool isArtifact(RuntimeStreamingPreviewBlock block) =>
      block.blockType == StreamingContentBlockType.toolUse &&
      block.toolName?.trim() == 'create_visualization';

  /// Application arguments drive only a status. Never parse them as a visual.
  static bool isApplication(RuntimeStreamingPreviewBlock block) =>
      block.blockType == StreamingContentBlockType.toolUse &&
      block.toolName?.trim() == 'create_application';

  /// Invalidation key for append-only arguments. Scan the JSON string in place
  /// so each script token does not decode the document or rebuild the row.
  static int htmlPreviewBoundary(String raw) {
    final field = _sourceField.firstMatch(raw);
    if (field == null) return -1;
    return _markupEnd(raw, field.end, encoded: true);
  }

  /// Defer native view creation for metadata, CSS and empty drawing surfaces.
  /// Keep script bytes out of the preview bridge even on the final delta.
  static String? previewMarkup(String? source) {
    if (source == null) return null;
    final scripts = <(int, int)>[];
    final end = _markupEnd(source, 0, scripts: scripts);
    if (end < 0) return null;
    if (scripts.isEmpty) return source.substring(0, end);
    final preview = StringBuffer();
    var cursor = 0;
    for (final (start, stop) in scripts) {
      if (start >= end) break;
      preview.write(source.substring(cursor, start));
      cursor = stop;
    }
    preview.write(source.substring(cursor, end));
    return preview.toString();
  }

  // Stream milestones are candidates only. The WebView checks SVG ancestry,
  // closed controls and actual visibility before announcing a paint.
  static int _markupEnd(String text, int start,
      {bool encoded = false, List<(int, int)>? scripts}) {
    var end = -1;
    var cursor = start;
    while (cursor < text.length) {
      final index = text.indexOf(encoded ? _jsonBoundary : '<', cursor);
      if (index < 0 || text[index] == '"') break;
      if (text[index] == r'\') {
        // Both an escaped quote and an escaped backslash are literal text.
        cursor = index + 2;
        continue;
      }
      final comment = text.startsWith('<!--', index);
      if (comment || text.startsWith('<![CDATA[', index)) {
        final stop =
            text.indexOf(comment ? '-->' : ']]>', index + (comment ? 4 : 9));
        if (stop < 0) break;
        cursor = stop + 3;
        continue;
      }
      final tag = _tag.matchAsPrefix(text, index);
      if (tag == null) {
        // A partial quoted attribute can itself contain apparent tags.
        if (_tagStart.matchAsPrefix(text, index) != null) break;
        cursor = index + 1;
        continue;
      }
      cursor = tag.end;
      final name = tag[2]!.toLowerCase();
      if (tag[1] != null) {
        if (!_nonPainting.contains(name)) end = cursor;
        continue;
      }
      final rawEnd = _rawEnds[name];
      if (rawEnd != null) {
        final close = (encoded ? rawEnd.encoded : rawEnd.decoded)
            .allMatches(text, cursor)
            .firstOrNull;
        if (close == null) break;
        cursor = close.end;
        if (name == 'script') scripts?.add((index, cursor));
        if (name == 'textarea') end = cursor;
      } else if (name == 'img' ||
          name == 'input' ||
          (_shapes.contains(name) && tag[0]!.endsWith('/>'))) {
        end = cursor;
      }
    }
    return end;
  }

  static final _sourceField = RegExp(r'"source"\s*:\s*"');
  static final _jsonBoundary = RegExp(r'<|"|\\["\\]');
  static final _tagStart = RegExp(r'<(?:\\?/)?[a-z]', caseSensitive: false);
  static final _tag = RegExp(
    r'''<(\\?/)?([a-z][\w:-]*)(?=[\s/>\\])(?:[^<>"']|"[^"]*"|'[^']*')*>''',
    caseSensitive: false,
  );
  // JSON may escape the slash in </g> or <path/>. Raw-text elements can
  // contain arbitrary tag-shaped strings, including complete SVG fragments.
  static final _rawEnds = {
    for (final name in ['script', 'style', 'title', 'textarea'])
      name: (
        encoded:
            RegExp(r'<\\?/' + name + r'(?:\s|\\[nrt])*>', caseSensitive: false),
        decoded: RegExp('</$name' r'\s*>', caseSensitive: false),
      ),
  };
  static const _nonPainting = {
    'head',
    'canvas',
    'defs',
    'script',
    'style',
    'title'
  };
  static const _shapes = {
    'path',
    'rect',
    'circle',
    'ellipse',
    'line',
    'polyline',
    'polygon',
    'image',
    'use'
  };

  RuntimeArtifactPreview? parse({
    required RuntimeStreamingPreviewMessage message,
    required RuntimeStreamingPreviewBlock block,
    required String turnId,
    bool includePartialHtml = true,
  }) {
    if (!isArtifact(block)) return null;

    // Decode once at the end. Parsing incomplete JSON for each field throws
    // four FormatExceptions for every chunk of a growing document.
    final raw = block.text;
    final complete =
        raw.trimRight().endsWith('}') ? _tryDecodeCompleteJson(raw) : null;
    String? field(String key) {
      if (complete is Map<String, dynamic> && complete[key] is String) {
        return complete[key] as String;
      }
      return _extractJsonStringValue(raw, key);
    }

    final artifactId = field('id')?.trim();
    final title = field('title')?.trim();
    final type = ArtifactTypeX.fromWireValue(field('type')?.trim() ?? 'html');
    final source =
        (includePartialHtml || type == ArtifactType.svg || complete != null)
            ? field('source')
            : null;

    // Return preview even if source is empty (streaming in progress)
    return RuntimeArtifactPreview(
      turnId: turnId,
      entryId: block.contentBlockId,
      artifactId: artifactId == null || artifactId.isEmpty
          ? 'runtime-artifact'
          : artifactId,
      title: title == null || title.isEmpty ? '可视化' : title,
      type: type,
      providerCallId: block.toolUseId?.trim(),
      source: source ?? '', // Allow empty source during streaming
      sourcePath:
          'runtime://create_visualization/${block.toolUseId ?? block.contentBlockId}',
      createdAt: block.createdAt,
      updatedAt: block.updatedAt,
    );
  }

  String? _extractJsonStringValue(String raw, String key) {
    final keyIndex = raw.indexOf('"$key"');
    if (keyIndex == -1) {
      return null;
    }
    final colonIndex = raw.indexOf(':', keyIndex);
    if (colonIndex == -1) {
      return null;
    }
    var quoteIndex = colonIndex + 1;
    while (quoteIndex < raw.length &&
        (raw[quoteIndex] == ' ' ||
            raw[quoteIndex] == '\n' ||
            raw[quoteIndex] == '\r' ||
            raw[quoteIndex] == '\t')) {
      quoteIndex += 1;
    }
    if (quoteIndex >= raw.length || raw[quoteIndex] != '"') {
      return null;
    }

    final buffer = StringBuffer();
    var escaped = false;
    for (var index = quoteIndex + 1; index < raw.length; index += 1) {
      final char = raw[index];
      if (escaped) {
        switch (char) {
          case '"':
            buffer.write('"');
            break;
          case '\\':
            buffer.write(r'\');
            break;
          case '/':
            buffer.write('/');
            break;
          case 'b':
            buffer.write('\b');
            break;
          case 'f':
            buffer.write('\f');
            break;
          case 'n':
            buffer.write('\n');
            break;
          case 'r':
            buffer.write('\r');
            break;
          case 't':
            buffer.write('\t');
            break;
          case 'u':
            if (index + 4 >= raw.length) {
              return buffer.toString();
            }
            final hex = raw.substring(index + 1, index + 5);
            final codePoint = int.tryParse(hex, radix: 16);
            if (codePoint == null) {
              return buffer.toString();
            }
            buffer.write(String.fromCharCode(codePoint));
            index += 4;
            break;
          default:
            buffer.write(char);
            break;
        }
        escaped = false;
        continue;
      }
      if (char == r'\') {
        escaped = true;
        continue;
      }
      if (char == '"') {
        return buffer.toString();
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  Object? _tryDecodeCompleteJson(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }
}
