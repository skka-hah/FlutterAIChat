import 'package:markdown/markdown.dart' as md;

/// Recognizes top-level Answer UI fences (` ```ui ` / `~~~ui`).
///
/// Kept free of Flutter widget imports so model and service layers can scan
/// Answer UI blocks without pulling UI rendering code into their import graph.
class AnswerUiFenceSyntax extends md.BlockSyntax {
  AnswerUiFenceSyntax({String fenceTag = 'ui'})
      : _opening = RegExp(
            '^ {0,3}(```+|~~~+)[ \\t]*${RegExp.escape(fenceTag)}[ \\t]*\$');

  final RegExp _opening;

  @override
  RegExp get pattern => _opening;

  @override
  bool canParse(md.BlockParser parser) =>
      parser.parentSyntax == null && super.canParse(parser);

  @override
  md.Node parse(md.BlockParser parser) {
    final marker = pattern.firstMatch(parser.current.content)![1]!;
    final closing = RegExp('^ {0,3}${marker[0]}{${marker.length},}[ \\t]*\$');
    final start = parser.lines.indexOf(parser.current);
    final block = md.Element.empty('answer-ui');
    block.attributes['line'] = start.toString();
    parser.advance();
    final lines = <String>[];
    while (!parser.isDone) {
      final line = parser.current.content;
      parser.advance();
      if (closing.hasMatch(line)) {
        block.attributes['closed'] = 'true';
        break;
      }
      lines.add(line);
    }
    block.attributes['source'] = lines.join('\n');
    block.attributes['length'] =
        (lines.length + (block.attributes.containsKey('closed') ? 2 : 1))
            .toString();
    return block;
  }
}
