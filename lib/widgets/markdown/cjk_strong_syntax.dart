import 'package:markdown/markdown.dart' as md;

/// Allows strong labels such as `**平台：**支持` in unspaced CJK prose.
class CjkStrongSyntax extends md.EmphasisSyntax {
  CjkStrongSyntax() : super.asterisk();

  static final _cjk = RegExp(
    r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}'
    r'\u3001-\u303F\uFF01-\uFF65]',
    unicode: true,
  );
  static final _word = RegExp(r'[\p{L}\p{N}]', unicode: true);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    if (match.end - match.start == 2 &&
        match.start > 0 &&
        match.end < parser.source.length) {
      final left = parser.source[match.start - 1];
      final right = parser.source[match.end];
      final punctuation = md.DelimiterRun.unicodePunctuationPattern;
      if ((_cjk.hasMatch(left) || _cjk.hasMatch(right)) &&
          ((punctuation.hasMatch(left) && _word.hasMatch(right)) ||
              (punctuation.hasMatch(right) && _word.hasMatch(left)))) {
        final run = _CjkStrongRun(this);
        parser.pushDelimiter(run);
        parser.addNode(run.node);
        return true;
      }
    }
    return super.onMatch(parser, match);
  }
}

// Treat this boundary like an ordinary intra-word asterisk pair. The Markdown
// parser still owns matching, nesting, and leaving unmatched markers literal.
class _CjkStrongRun implements md.DelimiterRun {
  _CjkStrongRun(this.syntax);

  @override
  final CjkStrongSyntax syntax;
  @override
  md.Text node = md.Text('**');
  @override
  int get char => node.text.codeUnitAt(0);
  @override
  int get length => node.text.length;
  @override
  List<md.DelimiterTag> get tags => syntax.tags!;
  @override
  bool isActive = true;
  @override
  bool get allowIntraWord => true;
  @override
  bool get canOpen => true;
  @override
  bool get canClose => true;
}
