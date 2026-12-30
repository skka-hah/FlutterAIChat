import 'package:markdown/markdown.dart' as md;

/// Recognize top-level native component fences, leaving examples inert.
class ComponentSyntax extends md.BlockSyntax {
  const ComponentSyntax();
  static final _opening = RegExp(r'^ {0,3}(```|~~~)[ \t]*component[ \t]*$');

  @override
  RegExp get pattern => _opening;

  @override
  bool canParse(md.BlockParser parser) =>
      parser.parentSyntax == null && super.canParse(parser);

  @override
  md.Node parse(md.BlockParser parser) {
    final marker = pattern.firstMatch(parser.current.content)![1]!;
    final start = parser.lines.indexOf(parser.current);
    final block = md.Element.empty('inline-component');
    block.attributes['line'] = start.toString();
    parser.advance();
    final lines = <String>[];
    while (!parser.isDone) {
      final line = parser.current.content;
      parser.advance();
      if (line.trim() == marker) {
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
