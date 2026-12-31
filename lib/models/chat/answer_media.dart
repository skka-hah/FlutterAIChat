import 'dart:convert';

import 'package:markdown/markdown.dart' as md;

import '../artifact/artifact_turn_projection.dart';
import 'answer_math_block_syntax.dart';
import 'answer_ui_fence_syntax.dart';

/// Markdown fence for a user-facing reference to a successful tool result.
const answerMediaFence = 'answer-media';

/// The two kinds of read-only media that can be placed in an assistant answer.
enum AnswerMediaKind { photo, visualization }

/// Model-authored placement request. The host resolves the ID within the turn.
final class AnswerMediaReference {
  const AnswerMediaReference._(this.kind, this.id, this.caption);

  /// Selects the host's photo or visualization lookup.
  final AnswerMediaKind kind;

  /// The exact photoId or artifactId supplied by the host.
  final String id;

  /// Plain-text context that is useful when the media is unavailable.
  final String caption;

  static const _maxSourceLength = 2048;
  static final _photoId = RegExp(r'^[a-f0-9]{12}$');
  static final _visualizationId = RegExp(r'^[a-z0-9-]{1,40}$');
  static final _whitespace = RegExp(r'\s+');

  /// Accept one small JSON object with an opaque ID and a readable caption.
  static AnswerMediaReference? parse(String source) {
    if (source.length > _maxSourceLength) return null;
    try {
      final value = jsonDecode(source);
      if (value is! Map<String, dynamic> || value.length != 3) return null;
      final id = value['id'];
      final label = value['caption'];
      if (id is! String || label is! String) return null;
      final kind = switch (value['type']) {
        'photo' when _photoId.hasMatch(id) => AnswerMediaKind.photo,
        'visualization' when _visualizationId.hasMatch(id) =>
          AnswerMediaKind.visualization,
        _ => null,
      };
      final caption = label.replaceAll(_whitespace, ' ').trim();
      if (kind == null || caption.isEmpty || caption.runes.length > 240) {
        return null;
      }
      return AnswerMediaReference._(kind, id, caption);
    } on FormatException {
      return null;
    }
  }
}

/// A view-only value backed by an eligible, successful host result.
sealed class ResolvedAnswerMedia {
  const ResolvedAnswerMedia();
}

/// A photo from the bounded candidate list returned by a tool in the turn.
final class ResolvedAnswerPhoto extends ResolvedAnswerMedia {
  const ResolvedAnswerPhoto({required this.url, required this.description});

  /// The validated image URL from the successful receipt.
  final String url;

  /// The candidate description supplied alongside that URL.
  final String description;
}

/// An existing visualization that is being placed within the final answer.
final class ResolvedAnswerVisualization extends ResolvedAnswerMedia {
  const ResolvedAnswerVisualization({
    required this.projection,
    required this.logicalId,
  });

  /// The same result and source used by the standalone visualization row.
  final ArtifactTurnProjection projection;

  /// Identity shared with the existing preview surface during handoff.
  final String? logicalId;
}

/// Recognizes complete or pending top-level answer media fences.
class AnswerMediaSyntax extends md.BlockSyntax {
  const AnswerMediaSyntax();

  static final _opening =
      RegExp(r'^ {0,3}(```+|~~~+)[ \t]*answer-media[ \t]*$');

  @override
  RegExp get pattern => _opening;

  @override
  bool canParse(md.BlockParser parser) =>
      parser.parentSyntax == null && super.canParse(parser);

  @override
  md.Element parse(md.BlockParser parser) {
    final start = parser.lines.indexOf(parser.current);
    final marker = _opening.firstMatch(parser.current.content)![1]!;
    final closing = RegExp('^ {0,3}${marker[0]}{${marker.length},}[ \\t]*\$');
    final node = md.Element.empty(answerMediaFence);
    final source = StringBuffer();
    var length = 1;
    parser.advance();
    while (!parser.isDone) {
      final line = parser.current.content;
      parser.advance();
      length++;
      if (closing.hasMatch(line)) {
        node.attributes['closed'] = 'true';
        break;
      }
      if (source.length <= AnswerMediaReference._maxSourceLength) {
        final remaining =
            AnswerMediaReference._maxSourceLength + 1 - source.length;
        source.writeln(
            line.length > remaining ? line.substring(0, remaining) : line);
      }
    }
    node.attributes
      ..['line'] = start.toString()
      ..['length'] = length.toString()
      ..['source'] = source.toString().trimRight();
    return node;
  }
}

/// Returns only valid, closed references at their original zero-based lines.
List<({int line, AnswerMediaReference reference})> parseAnswerMediaReferences(
  String text, {
  String answerUiFenceTag = 'ui',
}) {
  if (!text.contains(answerMediaFence)) return const [];
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: [
      const AnswerMediaSyntax(),
      AnswerUiFenceSyntax(fenceTag: answerUiFenceTag),
      const MathBlockSyntax(),
    ],
  );
  return [
    for (final node in document.parse(text).whereType<md.Element>())
      if (node.tag == answerMediaFence && node.attributes['closed'] == 'true')
        if (AnswerMediaReference.parse(node.attributes['source']!)
            case final reference?)
          (line: int.parse(node.attributes['line']!), reference: reference),
  ];
}
